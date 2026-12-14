import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';

import '../../application/guardian_controller.dart';
import '../../application/guardian_offline_sms_controller.dart';
import '../../application/locale_controller.dart';
import '../../core/theme/app_theme.dart';
import '../../data/services/sos_alert_bridge.dart';
import '../../domain/models/guardian.dart';
import '../../domain/models/offline_sms_packet.dart';
import '../../domain/models/routing_models.dart';

const String _viewerMapboxAccessToken = String.fromEnvironment('ACCESS_TOKEN');

class GuardianLiveViewerScreen extends ConsumerStatefulWidget {
  final String wardUserId;
  final String wardName;
  final String relationship;
  final Widget Function(BuildContext context, WardLiveSummary? summary)?
      mapBuilder;

  const GuardianLiveViewerScreen({
    super.key,
    required this.wardUserId,
    required this.wardName,
    required this.relationship,
    this.mapBuilder,
  });

  @override
  ConsumerState<GuardianLiveViewerScreen> createState() =>
      _GuardianLiveViewerScreenState();
}

class _GuardianLiveViewerScreenState
    extends ConsumerState<GuardianLiveViewerScreen> {
  static const Color _googleBlueCasing = Color(0xFF174EA6);
  static const Color _googleBlueCore = Color(0xFF4285F4);
  static const Color _googleBlueDot = Color(0xFF1A73E8);
  static const Color _googleRedPin = Color(0xFFEA4335);

  Timer? _pollTimer;
  StreamSubscription<WardNavigationTarget>? _sosResolvedSub;
  String? _resolvedNoticeMessage;
  MapboxMap? _mapboxMap;
  PolylineAnnotationManager? _routeCasingManager;
  PolylineAnnotation? _routeCasingAnnotation;
  PolylineAnnotationManager? _routeLineManager;
  PolylineAnnotation? _routeLineAnnotation;
  CircleAnnotationManager? _destPinManager;
  CircleAnnotation? _destPinAnnotation;
  PointAnnotationManager? _wardMarkerManager;
  PointAnnotation? _wardMarkerAnnotation;
  Uint8List? _wardNormalMarkerPng;
  Uint8List? _wardSosMarkerPng;
  bool _isSyncingMap = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ref.read(guardianOfflineSmsControllerProvider.notifier).syncBufferedMessages(),
      );
      _refreshSummary(silent: false);
    });
    _sosResolvedSub = ref
        .read(sosAlertBridgeProvider)
        .onSosResolved
        .listen(_handleSosResolvedSignal);
    _pollTimer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (mounted) {
        _refreshSummary(silent: true);
      }
    });
  }

  void _handleSosResolvedSignal(WardNavigationTarget target) {
    if (!mounted) return;
    if (target.wardId.isNotEmpty && target.wardId != widget.wardUserId) {
      return;
    }
    final displayName = target.wardName.trim().isNotEmpty &&
            target.wardName.trim() != 'Protected Member'
        ? target.wardName.trim()
        : widget.wardName;
    setState(() {
      _resolvedNoticeMessage =
          '$displayName has stopped the emergency alert.';
    });
    unawaited(_refreshSummary(silent: true));
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    unawaited(_sosResolvedSub?.cancel());
    _routeCasingAnnotation = null;
    _routeCasingManager = null;
    _routeLineAnnotation = null;
    _routeLineManager = null;
    _destPinAnnotation = null;
    _destPinManager = null;
    _wardMarkerAnnotation = null;
    _wardMarkerManager = null;
    _mapboxMap = null;
    super.dispose();
  }

  Future<void> _refreshSummary({required bool silent}) async {
    unawaited(
      ref.read(guardianOfflineSmsControllerProvider.notifier).syncBufferedMessages(),
    );
    await ref
        .read(guardianControllerProvider.notifier)
        .loadWardLiveSummary(widget.wardUserId, silent: silent);
  }

  bool _shouldUseOfflineSmsMode({
    required WardLiveSummary? onlineSummary,
    required String? fetchError,
    required GuardianOfflineSmsState? offlineSms,
  }) {
    if (offlineSms == null) return false;
    if (onlineSummary == null || fetchError != null) return true;
    final onlineLoc = onlineSummary.currentLocation;
    if (onlineLoc == null ||
        onlineSummary.sharingStatus == WardSharingStatus.noActiveTrip) {
      return true;
    }
    final smsTime = offlineSms.lastReceivedAtUtc;
    if (smsTime != null && smsTime.isAfter(onlineLoc.recordedAtUtc)) {
      return true;
    }
    return false;
  }

  WardLiveSummary _buildOfflineMapSummary(
    WardLiveSummary? onlineSummary,
    GuardianOfflineSmsState offlineSms,
  ) {
    final recordedAt = offlineSms.lastReceivedAtUtc ?? DateTime.now().toUtc();
    final latest = offlineSms.latestPoint;
    final coords = offlineSms.trailPoints
        .map((p) => LatLngPoint(latitude: p.latitude, longitude: p.longitude))
        .toList();
    final routePolyline = coords.length >= 2
        ? CalculatedRouteResult.encodeLineStringGeometry(coords)
        : null;

    return WardLiveSummary(
      targetUserId: widget.wardUserId,
      targetDisplayName: widget.wardName,
      rahbarAccountNumber: onlineSummary?.rahbarAccountNumber ?? '',
      sharingStatus: WardSharingStatus.sosOverride,
      isSosActive: true,
      liveShareEnabled: onlineSummary?.liveShareEnabled ?? true,
      serverTimeUtc: recordedAt,
      currentLocation: latest != null
          ? WardCurrentLocation(
              latitude: latest.latitude,
              longitude: latest.longitude,
              recordedAtUtc: recordedAt,
              placeLabel: offlineSms.areaName,
            )
          : null,
      activeTrip: (routePolyline != null || offlineSms.destinationLabel != null)
          ? WardActiveTrip(
              tripId: 'offline-sms-${widget.wardUserId}',
              status: 'sos_offline_sms',
              startedAtUtc: recordedAt,
              destinationLabel: offlineSms.destinationLabel,
              routePolyline: routePolyline,
            )
          : null,
      recordsSummary: WardRecordsSummary(
        stopCount: offlineSms.historyStops.length,
      ),
    );
  }

  Future<void> _onMapCreated(MapboxMap map) async {
    _mapboxMap = map;
    final state = ref.read(guardianControllerProvider);
    final rawSummary = state.selectedWardSummary;
    final onlineSummary =
        (rawSummary != null && rawSummary.targetUserId == widget.wardUserId)
            ? rawSummary
            : null;
    final offlineSms =
        ref.read(guardianOfflineSmsControllerProvider)[widget.wardUserId];
    final useOffline = _shouldUseOfflineSmsMode(
      onlineSummary: onlineSummary,
      fetchError: state.error,
      offlineSms: offlineSms,
    );
    final effectiveSummary = useOffline && offlineSms != null
        ? _buildOfflineMapSummary(onlineSummary, offlineSms)
        : onlineSummary;
    await _syncMapToSummary(effectiveSummary, recenterCamera: true);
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
    _destPinManager ??= await map.annotations.createCircleAnnotationManager();
    if (_wardMarkerManager == null) {
      _wardMarkerManager = await map.annotations.createPointAnnotationManager();
      await _wardMarkerManager!.setIconAllowOverlap(true);
      await _wardMarkerManager!.setIconAnchor(IconAnchor.CENTER);
    }
    _wardNormalMarkerPng ??= await _renderWardMarkerPng(isSos: false);
    _wardSosMarkerPng ??= await _renderWardMarkerPng(isSos: true);
  }

  Future<Uint8List> _renderWardMarkerPng({required bool isSos}) async {
    const double size = 76.0;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final center = const Offset(size / 2, size / 2);

    final color = isSos ? AppTheme.primaryColor : _googleBlueDot;
    canvas.drawCircle(
      center,
      size * 0.44,
      Paint()..color = color.withValues(alpha: 0.22),
    );
    canvas.drawCircle(
      center,
      size * 0.28,
      Paint()..color = color,
    );
    canvas.drawCircle(
      center,
      size * 0.28,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5.0,
    );

    final image = await recorder.endRecording().toImage(
      size.toInt(),
      size.toInt(),
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  List<LatLngPoint> _decodePolylineSafely(WardActiveTrip? trip) {
    if (trip == null) return const <LatLngPoint>[];
    final decoded = trip.routeCoordinates;
    if (decoded.isNotEmpty) return decoded;

    final raw = trip.routePolyline;
    if (raw == null || raw.isEmpty) return const <LatLngPoint>[];
    try {
      final jsonVal = jsonDecode(raw);
      if (jsonVal is List) {
        final pts = <LatLngPoint>[];
        for (final entry in jsonVal) {
          final pt = LatLngPoint.fromGeoJsonCoordinate(entry);
          if (pt != null) pts.add(pt);
        }
        return pts;
      }
    } catch (_) {}
    return const <LatLngPoint>[];
  }

  Future<void> _clearAllMapAnnotations() async {
    if (_wardMarkerAnnotation != null && _wardMarkerManager != null) {
      await _wardMarkerManager!.delete(_wardMarkerAnnotation!);
      _wardMarkerAnnotation = null;
    }
    if (_routeCasingAnnotation != null && _routeCasingManager != null) {
      await _routeCasingManager!.delete(_routeCasingAnnotation!);
      _routeCasingAnnotation = null;
    }
    if (_routeLineAnnotation != null && _routeLineManager != null) {
      await _routeLineManager!.delete(_routeLineAnnotation!);
      _routeLineAnnotation = null;
    }
    if (_destPinAnnotation != null && _destPinManager != null) {
      await _destPinManager!.delete(_destPinAnnotation!);
      _destPinAnnotation = null;
    }
  }

  Future<void> _syncMapToSummary(
    WardLiveSummary? summary, {
    bool recenterCamera = false,
  }) async {
    final map = _mapboxMap;
    if (map == null || _isSyncingMap) return;

    _isSyncingMap = true;
    try {
      await _ensureAnnotationManagers(map);

      final bool canShowLocation = summary != null &&
          (summary.sharingStatus == WardSharingStatus.active ||
              summary.sharingStatus == WardSharingStatus.sosOverride) &&
          summary.currentLocation != null;

      if (!canShowLocation) {
        await _clearAllMapAnnotations();
        return;
      }

      final loc = summary.currentLocation!;
      final wardPoint = Point(
        coordinates: Position(loc.longitude, loc.latitude),
      );
      final markerBytes = summary.isSosActive
          ? (_wardSosMarkerPng ?? await _renderWardMarkerPng(isSos: true))
          : (_wardNormalMarkerPng ?? await _renderWardMarkerPng(isSos: false));

      if (_wardMarkerAnnotation == null) {
        _wardMarkerAnnotation = await _wardMarkerManager!.create(
          PointAnnotationOptions(
            geometry: wardPoint,
            image: markerBytes,
            iconSize: 0.9,
          ),
        );
      } else {
        _wardMarkerAnnotation!
          ..geometry = wardPoint
          ..image = markerBytes;
        await _wardMarkerManager!.update(_wardMarkerAnnotation!);
      }

      final routePoints = _decodePolylineSafely(summary.activeTrip);
      if (routePoints.length >= 2) {
        final line = LineString(
          coordinates: routePoints
              .map((p) => Position(p.longitude, p.latitude))
              .toList(),
        );
        if (_routeCasingAnnotation == null) {
          _routeCasingAnnotation = await _routeCasingManager!.create(
            PolylineAnnotationOptions(
              geometry: line,
              lineColor: _googleBlueCasing.toARGB32(),
              lineWidth: 8.5,
            ),
          );
        } else {
          _routeCasingAnnotation!.geometry = line;
          await _routeCasingManager!.update(_routeCasingAnnotation!);
        }
        if (_routeLineAnnotation == null) {
          _routeLineAnnotation = await _routeLineManager!.create(
            PolylineAnnotationOptions(
              geometry: line,
              lineColor: _googleBlueCore.toARGB32(),
              lineWidth: 5.0,
            ),
          );
        } else {
          _routeLineAnnotation!.geometry = line;
          await _routeLineManager!.update(_routeLineAnnotation!);
        }
      } else {
        if (_routeCasingAnnotation != null && _routeCasingManager != null) {
          await _routeCasingManager!.delete(_routeCasingAnnotation!);
          _routeCasingAnnotation = null;
        }
        if (_routeLineAnnotation != null && _routeLineManager != null) {
          await _routeLineManager!.delete(_routeLineAnnotation!);
          _routeLineAnnotation = null;
        }
      }

      final trip = summary.activeTrip;
      if (trip?.destinationLat != null && trip?.destinationLng != null) {
        final destPoint = Point(
          coordinates: Position(trip!.destinationLng!, trip.destinationLat!),
        );
        if (_destPinAnnotation == null) {
          _destPinAnnotation = await _destPinManager!.create(
            CircleAnnotationOptions(
              geometry: destPoint,
              circleRadius: 10.5,
              circleColor: _googleRedPin.toARGB32(),
              circleStrokeColor: Colors.white.toARGB32(),
              circleStrokeWidth: 2.8,
            ),
          );
        } else {
          _destPinAnnotation!.geometry = destPoint;
          await _destPinManager!.update(_destPinAnnotation!);
        }
      } else if (_destPinAnnotation != null && _destPinManager != null) {
        await _destPinManager!.delete(_destPinAnnotation!);
        _destPinAnnotation = null;
      }

      if (recenterCamera) {
        await map.setCamera(
          CameraOptions(
            center: wardPoint,
            zoom: 15.2,
          ),
        );
      }
    } catch (e) {
      debugPrint('Guardian Live Viewer map sync error: $e');
    } finally {
      _isSyncingMap = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final guardianState = ref.watch(guardianControllerProvider);
    final offlineSmsMap = ref.watch(guardianOfflineSmsControllerProvider);
    final isUrdu = ref.watch(localeProvider);

    final rawSummary = guardianState.selectedWardSummary;
    final WardLiveSummary? onlineSummary =
        (rawSummary != null && rawSummary.targetUserId == widget.wardUserId)
            ? rawSummary
            : null;
    final GuardianOfflineSmsState? offlineSms =
        offlineSmsMap[widget.wardUserId];
    final bool isOfflineSmsMode = _shouldUseOfflineSmsMode(
      onlineSummary: onlineSummary,
      fetchError: guardianState.error,
      offlineSms: offlineSms,
    );
    final WardLiveSummary? effectiveSummary = isOfflineSmsMode &&
            offlineSms != null
        ? _buildOfflineMapSummary(onlineSummary, offlineSms)
        : onlineSummary;

    ref.listen<GuardianState>(guardianControllerProvider, (prev, next) {
      final nextRaw = next.selectedWardSummary;
      final nextOnline =
          (nextRaw != null && nextRaw.targetUserId == widget.wardUserId)
              ? nextRaw
              : null;
      final currentOffline =
          ref.read(guardianOfflineSmsControllerProvider)[widget.wardUserId];
      final useOffline = _shouldUseOfflineSmsMode(
        onlineSummary: nextOnline,
        fetchError: next.error,
        offlineSms: currentOffline,
      );
      final targetSummary = useOffline && currentOffline != null
          ? _buildOfflineMapSummary(nextOnline, currentOffline)
          : nextOnline;
      if (targetSummary != null) {
        final prevRaw = prev?.selectedWardSummary;
        final hadLocation = prevRaw?.currentLocation != null;
        final hasLocation = targetSummary.currentLocation != null;
        final becameActive =
            prevRaw?.sharingStatus != WardSharingStatus.active &&
            targetSummary.sharingStatus == WardSharingStatus.active;
        unawaited(
          _syncMapToSummary(
            targetSummary,
            recenterCamera: (!hadLocation && hasLocation) || becameActive,
          ),
        );
      }
    });

    ref.listen<Map<String, GuardianOfflineSmsState>>(
      guardianOfflineSmsControllerProvider,
      (prev, next) {
        final nextOffline = next[widget.wardUserId];
        if (nextOffline == null) return;
        final gState = ref.read(guardianControllerProvider);
        final raw = gState.selectedWardSummary;
        final online =
            (raw != null && raw.targetUserId == widget.wardUserId) ? raw : null;
        final useOffline = _shouldUseOfflineSmsMode(
          onlineSummary: online,
          fetchError: gState.error,
          offlineSms: nextOffline,
        );
        if (!useOffline) return;
        final hadLoc = prev?[widget.wardUserId]?.latestPoint != null;
        final hasLoc = nextOffline.latestPoint != null;
        unawaited(
          _syncMapToSummary(
            _buildOfflineMapSummary(online, nextOffline),
            recenterCamera: !hadLoc && hasLoc,
          ),
        );
      },
    );

    final screenHeight = MediaQuery.sizeOf(context).height;
    final mapHeight = (screenHeight * 0.50).clamp(240.0, 440.0);

    return Scaffold(
      backgroundColor: AppTheme.backgroundColor,
      appBar: AppBar(
        backgroundColor: AppTheme.pakistanGreen,
        foregroundColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.wardName,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
            Text(
              (effectiveSummary?.wardRelationshipLabel?.trim().isNotEmpty ==
                      true)
                  ? effectiveSummary!.wardRelationshipLabel!.trim()
                  : widget.relationship,
              style: TextStyle(
                fontSize: 11.5,
                color: Colors.white.withValues(alpha: 0.85),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: AppStrings.get(isUrdu, 'retry_load'),
            onPressed: guardianState.isLoadingWardSummary
                ? null
                : () => _refreshSummary(silent: false),
            icon: guardianState.isLoadingWardSummary
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Column(
        children: [
          SizedBox(
            height: mapHeight,
            child: Stack(
              children: [
                Positioned.fill(
                  child: _buildMapArea(context, effectiveSummary, isUrdu),
                ),
                Positioned(
                  top: 12,
                  left: 12,
                  right: 12,
                  child: isOfflineSmsMode && offlineSms != null
                      ? _buildOfflineSmsTopBanner(offlineSms, isUrdu)
                      : _buildTopStatusPill(effectiveSummary, isUrdu),
                ),
                if (effectiveSummary?.currentLocation != null &&
                    (effectiveSummary?.sharingStatus ==
                            WardSharingStatus.active ||
                        effectiveSummary?.sharingStatus ==
                            WardSharingStatus.sosOverride) &&
                    widget.mapBuilder == null)
                  Positioned(
                    right: 12,
                    bottom: 12,
                    child: FloatingActionButton.small(
                      heroTag: 'guardian_viewer_recenter',
                      backgroundColor: AppTheme.surfaceColor,
                      foregroundColor: AppTheme.pakistanGreen,
                      tooltip: AppStrings.get(isUrdu, 'recenter'),
                      onPressed: () =>
                          _syncMapToSummary(effectiveSummary, recenterCamera: true),
                      child: const Icon(Icons.my_location_rounded),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(AppTheme.spacingMedium),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_resolvedNoticeMessage != null) ...[
                    _buildSosResolvedBanner(_resolvedNoticeMessage!),
                    const SizedBox(height: AppTheme.spacingSmall),
                  ],
                  if (guardianState.error != null && !isOfflineSmsMode) ...[
                    _buildErrorBanner(guardianState.error!, isUrdu),
                    const SizedBox(height: AppTheme.spacingSmall),
                  ],
                  if (isOfflineSmsMode && offlineSms != null)
                    _buildOfflineSmsBottomSummary(offlineSms, isUrdu)
                  else if (effectiveSummary == null &&
                      guardianState.isLoadingWardSummary)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 32),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (effectiveSummary != null)
                    _buildBottomSummary(effectiveSummary, isUrdu),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMapArea(
    BuildContext context,
    WardLiveSummary? summary,
    bool isUrdu,
  ) {
    if (widget.mapBuilder != null) {
      return widget.mapBuilder!(context, summary);
    }

    if (_viewerMapboxAccessToken.isEmpty) {
      return Container(
        color: const Color(0xFFE2E8F0),
        alignment: Alignment.center,
        child: Text(
          AppStrings.get(isUrdu, 'location_updating'),
          style: AppTheme.captionStyle,
        ),
      );
    }

    final loc = summary?.currentLocation;
    final canCenter = loc != null &&
        (summary?.sharingStatus == WardSharingStatus.active ||
            summary?.sharingStatus == WardSharingStatus.sosOverride);
    final centerLat = canCenter ? loc.latitude : 31.5204;
    final centerLng = canCenter ? loc.longitude : 74.3587;

    return MapWidget(
      key: ValueKey('guardian_live_map_${widget.wardUserId}'),
      styleUri: MapboxStyles.STANDARD,
      viewport: CameraViewportState(
        center: Point(coordinates: Position(centerLng, centerLat)),
        zoom: canCenter ? 14.5 : 11.0,
      ),
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
        Factory<OneSequenceGestureRecognizer>(() => EagerGestureRecognizer()),
      },
      onMapCreated: _onMapCreated,
    );
  }

  Widget _buildSosResolvedBanner(String message) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppTheme.lightGreenSurface,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
        border: Border.all(
          color: AppTheme.pakistanGreen.withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.verified_user_rounded,
            size: 20,
            color: AppTheme.pakistanGreen,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'SOS Resolved — Marked safe',
                  style: TextStyle(
                    color: AppTheme.pakistanGreen,
                    fontWeight: FontWeight.w800,
                    fontSize: 12.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  message,
                  style: AppTheme.bodyStyle.copyWith(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Dismiss',
            onPressed: () => setState(() => _resolvedNoticeMessage = null),
            icon: const Icon(
              Icons.close_rounded,
              size: 18,
              color: AppTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOfflineSmsTopBanner(
    GuardianOfflineSmsState offlineSms,
    bool isUrdu,
  ) {
    final timeSuffix = offlineSms.lastPacketTimeHhMm != null
        ? ' (${offlineSms.lastPacketTimeHhMm})'
        : '';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppTheme.primaryColor,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusPill),
        boxShadow: AppTheme.premiumShadow,
      ),
      child: Row(
        children: [
          const Icon(Icons.sms_failed_outlined, size: 17, color: Colors.white),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${AppStrings.get(isUrdu, 'offline_sms_mode_banner')}$timeSuffix',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOfflineSmsBottomSummary(
    GuardianOfflineSmsState offlineSms,
    bool isUrdu,
  ) {
    final currentArea = offlineSms.areaName?.trim().isNotEmpty == true
        ? offlineSms.areaName!.trim()
        : AppStrings.get(isUrdu, 'location_updating');
    final destination = offlineSms.destinationLabel?.trim().isNotEmpty == true
        ? offlineSms.destinationLabel!.trim()
        : AppStrings.get(isUrdu, 'no_destination_set');
    final isSignalWarning =
        offlineSms.signalStatus == CellularSignalStatus.low ||
        offlineSms.signalStatus == CellularSignalStatus.dropping;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isSignalWarning) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: offlineSms.signalStatus == CellularSignalStatus.dropping
                  ? AppTheme.primaryColor.withValues(alpha: 0.1)
                  : const Color(0xFFFEF3C7),
              borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
              border: Border.all(
                color: offlineSms.signalStatus == CellularSignalStatus.dropping
                    ? AppTheme.primaryColor.withValues(alpha: 0.45)
                    : AppTheme.warningColor.withValues(alpha: 0.45),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.signal_cellular_connected_no_internet_0_bar_rounded,
                  size: 18,
                  color: offlineSms.signalStatus == CellularSignalStatus.dropping
                      ? AppTheme.primaryColor
                      : const Color(0xFF92400E),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    offlineSms.signalStatus == CellularSignalStatus.dropping
                        ? AppStrings.get(isUrdu, 'signal_warning_drop')
                        : AppStrings.get(isUrdu, 'signal_warning_low'),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color:
                          offlineSms.signalStatus ==
                              CellularSignalStatus.dropping
                          ? AppTheme.primaryColor
                          : const Color(0xFF92400E),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppTheme.spacingSmall),
        ],
        Container(
          padding: const EdgeInsets.all(AppTheme.spacingMedium),
          decoration: BoxDecoration(
            color: AppTheme.surfaceColor,
            borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
            border: Border.all(
              color: AppTheme.primaryColor.withValues(alpha: 0.4),
            ),
            boxShadow: AppTheme.premiumShadow,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                AppStrings.get(isUrdu, 'current_area_label'),
                style: AppTheme.captionStyle.copyWith(fontSize: 11.5),
              ),
              const SizedBox(height: 2),
              Text(
                currentArea,
                style: AppTheme.bodyStyle.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 10),
              Text(
                AppStrings.get(isUrdu, 'destination_label'),
                style: AppTheme.captionStyle.copyWith(fontSize: 11.5),
              ),
              const SizedBox(height: 2),
              Text(
                destination,
                style: AppTheme.bodyStyle.copyWith(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        if (offlineSms.historyStops.isNotEmpty) ...[
          const SizedBox(height: AppTheme.spacingMedium),
          Text(
            AppStrings.get(isUrdu, 'day_stops_via_sms_title'),
            style: AppTheme.titleStyle.copyWith(fontSize: 15.5),
          ),
          const SizedBox(height: AppTheme.spacingSmall),
          Container(
            padding: const EdgeInsets.all(AppTheme.spacingMedium),
            decoration: BoxDecoration(
              color: AppTheme.surfaceColor,
              borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
              border: Border.all(
                color: AppTheme.textSecondary.withValues(alpha: 0.12),
              ),
              boxShadow: AppTheme.premiumShadow,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (int i = 0; i < offlineSms.historyStops.length; i++)
                  Padding(
                    padding: EdgeInsets.only(
                      bottom: i == offlineSms.historyStops.length - 1 ? 0 : 8,
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.pin_drop_outlined,
                          size: 16,
                          color: AppTheme.pakistanGreen,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            offlineSms.historyStops[i],
                            style: AppTheme.bodyStyle.copyWith(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
        if (offlineSms.smsEventNotes.isNotEmpty) ...[
          const SizedBox(height: AppTheme.spacingMedium),
          Text(
            AppStrings.get(isUrdu, 'sms_updates_title'),
            style: AppTheme.titleStyle.copyWith(fontSize: 15.5),
          ),
          const SizedBox(height: AppTheme.spacingSmall),
          Container(
            padding: const EdgeInsets.all(AppTheme.spacingMedium),
            decoration: BoxDecoration(
              color: AppTheme.surfaceColor,
              borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
              border: Border.all(
                color: AppTheme.textSecondary.withValues(alpha: 0.12),
              ),
              boxShadow: AppTheme.premiumShadow,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (int i = 0; i < offlineSms.smsEventNotes.length; i++)
                  Padding(
                    padding: EdgeInsets.only(
                      bottom: i == offlineSms.smsEventNotes.length - 1 ? 0 : 8,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Padding(
                          padding: EdgeInsets.only(top: 5),
                          child: Icon(
                            Icons.circle,
                            size: 7,
                            color: AppTheme.primaryColor,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            offlineSms.smsEventNotes[i],
                            style: AppTheme.bodyStyle.copyWith(fontSize: 12.5),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildTopStatusPill(WardLiveSummary? summary, bool isUrdu) {
    final status = summary?.sharingStatus ?? WardSharingStatus.noActiveTrip;
    final Color bgColor;
    final Color fgColor;
    final IconData icon;
    String text;

    switch (status) {
      case WardSharingStatus.sosOverride:
        bgColor = AppTheme.primaryColor;
        fgColor = Colors.white;
        icon = Icons.warning_amber_rounded;
        text = AppStrings.get(isUrdu, 'viewer_status_sos');
        break;
      case WardSharingStatus.active:
        bgColor = AppTheme.pakistanGreen;
        fgColor = Colors.white;
        icon = Icons.sensors_rounded;
        final recorded = summary?.currentLocation?.recordedAtUtc.toLocal();
        final timeSuffix = recorded != null
            ? ' • ${AppStrings.get(isUrdu, 'updated_at_prefix')} ${_formatTime(recorded)}'
            : '';
        text = '${AppStrings.get(isUrdu, 'viewer_status_active')}$timeSuffix';
        break;
      case WardSharingStatus.pausedByUser:
        bgColor = const Color(0xFFFEF3C7);
        fgColor = const Color(0xFF92400E);
        icon = Icons.pause_circle_outline_rounded;
        text = AppStrings.get(isUrdu, 'viewer_status_paused');
        break;
      case WardSharingStatus.noActiveTrip:
        bgColor = AppTheme.surfaceColor;
        fgColor = AppTheme.textPrimary;
        icon = Icons.directions_walk_rounded;
        text = AppStrings.get(isUrdu, 'viewer_status_idle');
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusPill),
        boxShadow: AppTheme.premiumShadow,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 17, color: fgColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: fgColor,
                fontWeight: FontWeight.w700,
                fontSize: 12.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(String message, bool isUrdu) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppTheme.errorColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
        border: Border.all(color: AppTheme.errorColor.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline_rounded, color: AppTheme.errorColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: AppTheme.captionStyle.copyWith(
                color: AppTheme.textPrimary,
                fontSize: 12,
              ),
            ),
          ),
          TextButton(
            onPressed: () => _refreshSummary(silent: false),
            child: Text(AppStrings.get(isUrdu, 'retry_load')),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomSummary(WardLiveSummary summary, bool isUrdu) {
    if (summary.sharingStatus == WardSharingStatus.pausedByUser) {
      return Container(
        padding: const EdgeInsets.all(AppTheme.spacingLarge),
        decoration: BoxDecoration(
          color: AppTheme.surfaceColor,
          borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
          border: Border.all(
            color: AppTheme.warningColor.withValues(alpha: 0.3),
          ),
          boxShadow: AppTheme.premiumShadow,
        ),
        child: Column(
          children: [
            const Icon(
              Icons.lock_clock_outlined,
              color: AppTheme.warningColor,
              size: 36,
            ),
            const SizedBox(height: 10),
            Text(
              AppStrings.get(isUrdu, 'viewer_paused_notice'),
              textAlign: TextAlign.center,
              style: AppTheme.bodyStyle.copyWith(fontSize: 13.5),
            ),
          ],
        ),
      );
    }

    if (summary.sharingStatus == WardSharingStatus.noActiveTrip) {
      return Container(
        padding: const EdgeInsets.all(AppTheme.spacingLarge),
        decoration: BoxDecoration(
          color: AppTheme.surfaceColor,
          borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
          border: Border.all(
            color: AppTheme.textSecondary.withValues(alpha: 0.16),
          ),
          boxShadow: AppTheme.premiumShadow,
        ),
        child: Column(
          children: [
            Icon(
              Icons.map_outlined,
              color: AppTheme.textSecondary.withValues(alpha: 0.6),
              size: 36,
            ),
            const SizedBox(height: 10),
            Text(
              AppStrings.get(isUrdu, 'viewer_idle_notice'),
              textAlign: TextAlign.center,
              style: AppTheme.captionStyle.copyWith(fontSize: 13),
            ),
          ],
        ),
      );
    }

    final currentArea = summary.currentLocation?.placeLabel?.trim().isNotEmpty ==
            true
        ? summary.currentLocation!.placeLabel!.trim()
        : AppStrings.get(isUrdu, 'location_updating');
    final destination =
        summary.activeTrip?.destinationLabel?.trim().isNotEmpty == true
            ? summary.activeTrip!.destinationLabel!.trim()
            : AppStrings.get(isUrdu, 'no_destination_set');
    final etaDist = _formatEtaAndDistance(summary.activeTrip);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(AppTheme.spacingMedium),
          decoration: BoxDecoration(
            color: AppTheme.surfaceColor,
            borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
            border: Border.all(
              color: summary.isSosActive
                  ? AppTheme.primaryColor.withValues(alpha: 0.4)
                  : AppTheme.pakistanGreen.withValues(alpha: 0.2),
            ),
            boxShadow: AppTheme.premiumShadow,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                AppStrings.get(isUrdu, 'current_area_label'),
                style: AppTheme.captionStyle.copyWith(fontSize: 11.5),
              ),
              const SizedBox(height: 2),
              Text(
                currentArea,
                style: AppTheme.bodyStyle.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 10),
              Text(
                AppStrings.get(isUrdu, 'destination_label'),
                style: AppTheme.captionStyle.copyWith(fontSize: 11.5),
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      destination,
                      style: AppTheme.bodyStyle.copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (etaDist != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.lightGreenSurface,
                        borderRadius: BorderRadius.circular(
                          AppTheme.cornerRadiusPill,
                        ),
                      ),
                      child: Text(
                        etaDist,
                        style: const TextStyle(
                          color: AppTheme.pakistanGreen,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: AppTheme.spacingMedium),
        Row(
          children: [
            _buildStatTile(
              AppStrings.get(isUrdu, 'summary_stops'),
              '${summary.recordsSummary.stopCount}',
            ),
            const SizedBox(width: 8),
            _buildStatTile(
              AppStrings.get(isUrdu, 'summary_deviations'),
              '${summary.recordsSummary.deviationCount}',
            ),
            const SizedBox(width: 8),
            _buildStatTile(
              AppStrings.get(isUrdu, 'summary_gps_losses'),
              '${summary.recordsSummary.gpsLossCount}',
            ),
          ],
        ),
        const SizedBox(height: AppTheme.spacingMedium),
        Text(
          AppStrings.get(isUrdu, 'records_summary_title'),
          style: AppTheme.titleStyle.copyWith(fontSize: 15.5),
        ),
        const SizedBox(height: AppTheme.spacingSmall),
        if (summary.recordsSummary.events.isNotEmpty)
          Container(
            padding: const EdgeInsets.all(AppTheme.spacingMedium),
            decoration: BoxDecoration(
              color: AppTheme.surfaceColor,
              borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
              border: Border.all(
                color: AppTheme.textSecondary.withValues(alpha: 0.12),
              ),
              boxShadow: AppTheme.premiumShadow,
            ),
            child: Column(
              children: [
                for (int i = 0; i < summary.recordsSummary.events.length; i++)
                  _buildEventRow(
                    summary.recordsSummary.events[i],
                    isUrdu,
                    isLast: i == summary.recordsSummary.events.length - 1,
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildStatTile(String label, String value) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
        decoration: BoxDecoration(
          color: AppTheme.surfaceColor,
          borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
          border: Border.all(
            color: AppTheme.textSecondary.withValues(alpha: 0.14),
          ),
        ),
        child: Column(
          children: [
            Text(
              value,
              style: AppTheme.titleStyle.copyWith(
                fontWeight: FontWeight.w800,
                color: AppTheme.pakistanGreen,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.captionStyle.copyWith(fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEventRow(
    WardTripEvent event,
    bool isUrdu, {
    required bool isLast,
  }) {
    final title = AppStrings.get(isUrdu, 'evt_${event.eventType}');
    final displayTitle =
        title == 'evt_${event.eventType}' ? event.eventType : title;
    final place = event.placeLabel?.trim();
    final timeStr = _formatTime(event.occurredAtUtc.toLocal());

    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Icon(
              Icons.circle,
              size: 8,
              color: event.eventType == 'sos_activated'
                  ? AppTheme.primaryColor
                  : (event.eventType == 'sos_resolved'
                      ? AppTheme.safeColor
                      : AppTheme.pakistanGreen),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  place != null && place.isNotEmpty
                      ? '$displayTitle • $place'
                      : displayTitle,
                  style: AppTheme.bodyStyle.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  timeStr,
                  style: AppTheme.captionStyle.copyWith(fontSize: 11),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String? _formatEtaAndDistance(WardActiveTrip? trip) {
    if (trip == null) return null;
    final parts = <String>[];
    if (trip.etaSeconds != null && trip.etaSeconds! > 0) {
      final mins = (trip.etaSeconds! / 60.0).ceil();
      parts.add('$mins min');
    }
    if (trip.remainingDistanceMeters != null &&
        trip.remainingDistanceMeters! > 0) {
      final meters = trip.remainingDistanceMeters!;
      if (meters >= 1000) {
        parts.add('${(meters / 1000.0).toStringAsFixed(1)} km');
      } else {
        parts.add('${meters.round()} m');
      }
    }
    if (parts.isEmpty) return null;
    return parts.join(' • ');
  }

  String _formatTime(DateTime local) {
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }
}
