import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';
import 'package:rahbar/core/theme/app_theme.dart';

const String _mapboxToken = String.fromEnvironment('ACCESS_TOKEN');

/// Disposable Batch 1 Proof-of-Concept screen for verifying Mapbox Maps SDK
/// rendering and offline tile-region + style-pack persistence for a small
/// Lahore test area (Gulberg / Model Town).
class MapboxPocScreen extends StatefulWidget {
  const MapboxPocScreen({super.key});

  @override
  State<MapboxPocScreen> createState() => _MapboxPocScreenState();
}

class _MapboxPocScreenState extends State<MapboxPocScreen> {
  static const String _regionId = 'lahore-gulberg-modeltown-poc';
  static const String _styleUri = MapboxStyles.STANDARD;

  // Center near Kalma Chowk / Model Town / Gulberg, Lahore
  static final Point _lahoreCenter = Point(
    coordinates: Position(74.3375, 31.4975),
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

  bool _isInitializing = true;
  bool _isDownloading = false;
  bool _hasDownloadedRegion = false;
  bool _isStackConnected = true;

  double _styleProgress = 0.0;
  double _tileProgress = 0.0;
  String _statusMessage = 'Checking existing offline packages...';
  String? _errorMessage;
  String? _savedSummary;

  @override
  void initState() {
    super.initState();
    _initManagers();
  }

  @override
  void dispose() {
    // Restore Mapbox stack connectivity when leaving the PoC screen so other
    // parts of any test session start cleanly.
    OfflineSwitch.shared.setMapboxStackConnected(true);
    super.dispose();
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

      if (!mounted) return;
      final isReady = existingRegion != null &&
          existingRegion.completedResourceCount > 0 &&
          existingStyle != null;

      setState(() {
        _offlineManager = offlineManager;
        _tileStore = tileStore;
        _isStackConnected = connected;
        _hasDownloadedRegion = isReady;
        _isInitializing = false;
        if (existingRegion != null &&
            existingRegion.completedResourceCount > 0 &&
            existingStyle != null) {
          final sizeMb =
              (existingRegion.completedResourceSize / (1024 * 1024))
                  .toStringAsFixed(2);
          _styleProgress = 1.0;
          _tileProgress = 1.0;
          _savedSummary =
              'Saved "$_regionId" ($sizeMb MB tiles, ${existingRegion.completedResourceCount} resources)';
          _statusMessage = 'Offline package present on device.';
        } else {
          _savedSummary = null;
          _statusMessage =
              'Ready to download Gulberg / Model Town test region.';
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

  Future<void> _toggleStackConnectivity() async {
    try {
      final next = !_isStackConnected;
      await OfflineSwitch.shared.setMapboxStackConnected(next);
      if (!mounted) return;
      setState(() {
        _isStackConnected = next;
        _statusMessage = next
            ? 'Mapbox network stack CONNECTED.'
            : 'Mapbox network stack DISCONNECTED (simulated offline).';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = 'Failed to toggle Mapbox network stack: $e');
    }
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
                          onMapLoadErrorListener: (error) {
                            if (!mounted) return;
                            setState(() {
                              _errorMessage = 'Map load error: ${error.message}';
                            });
                          },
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
                _buildControlPanel(),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildTopStatusPill() {
    final bool isOfflineSim = !_isStackConnected;
    final Color badgeColor =
        isOfflineSim ? AppTheme.warningColor : AppTheme.pakistanGreen;

    return Material(
      color: Colors.white.withValues(alpha: 0.94),
      borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(
              isOfflineSim ? Icons.cloud_off_rounded : Icons.cloud_done_rounded,
              size: 18,
              color: badgeColor,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                isOfflineSim
                    ? 'Mapbox Stack: Offline Simulation (Maps Only)'
                    : 'Mapbox Stack: Connected (Punjab → Lahore PoC)',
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

  Widget _buildControlPanel() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppTheme.spacingMedium),
      decoration: BoxDecoration(
        color: AppTheme.surfaceColor,
        border: Border(
          top: BorderSide(color: AppTheme.textSecondary.withValues(alpha: 0.15)),
        ),
        boxShadow: AppTheme.premiumShadow,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.layers_rounded,
                  color: AppTheme.pakistanGreen, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Region: Gulberg / Model Town (Zoom 11–16)',
                  style: AppTheme.bodyStyle.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            _savedSummary ?? _statusMessage,
            style: AppTheme.captionStyle,
          ),
          const SizedBox(height: 4),
          Text(
            'Visual map tiles only (no offline routing or search in Batch 1).',
            style: AppTheme.captionStyle.copyWith(
              fontSize: 11,
              color: AppTheme.textSecondary,
            ),
          ),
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
                style: AppTheme.captionStyle.copyWith(color: AppTheme.errorColor),
              ),
            ),
          ],
          if (_isDownloading || _styleProgress > 0 || _tileProgress > 0) ...[
            const SizedBox(height: 10),
            _buildProgressRow('Style Pack', _styleProgress),
            const SizedBox(height: 6),
            _buildProgressRow('Tile Region', _tileProgress),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                onPressed: (_isInitializing ||
                        _isDownloading ||
                        _mapboxToken.isEmpty)
                    ? null
                    : _downloadTestRegion,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.pakistanGreen,
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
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
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              OutlinedButton.icon(
                onPressed: (_isInitializing ||
                        _isDownloading ||
                        _mapboxToken.isEmpty)
                    ? null
                    : _toggleStackConnectivity,
                style: OutlinedButton.styleFrom(
                  foregroundColor: _isStackConnected
                      ? AppTheme.textPrimary
                      : AppTheme.warningColor,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                ),
                icon: Icon(
                  _isStackConnected
                      ? Icons.signal_wifi_off_rounded
                      : Icons.wifi_rounded,
                  size: 18,
                ),
                label: Text(
                  _isStackConnected ? 'Simulate Offline' : 'Reconnect Stack',
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              if (_hasDownloadedRegion)
                OutlinedButton.icon(
                  onPressed: (_isInitializing || _isDownloading)
                      ? null
                      : _deleteTestRegion,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.errorColor,
                    side: BorderSide(
                        color: AppTheme.errorColor.withValues(alpha: 0.4)),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  ),
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: const Text('Delete Region',
                      style: TextStyle(fontSize: 13)),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildProgressRow(String label, double value) {
    return Row(
      children: [
        SizedBox(
          width: 78,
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
