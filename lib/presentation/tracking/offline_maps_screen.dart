import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../application/locale_controller.dart';
import '../../application/offline_map_controller.dart';
import '../../core/theme/app_theme.dart';
import '../../domain/models/offline_map_package.dart';

const String _mapboxAccessToken = String.fromEnvironment('ACCESS_TOKEN');

class OfflineMapsScreen extends ConsumerStatefulWidget {
  const OfflineMapsScreen({super.key});

  @override
  ConsumerState<OfflineMapsScreen> createState() => _OfflineMapsScreenState();
}

class _OfflineMapsScreenState extends ConsumerState<OfflineMapsScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(offlineMapControllerProvider.notifier).ensureInitialized();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(offlineMapControllerProvider);
    final controller = ref.read(offlineMapControllerProvider.notifier);
    final isUrdu = ref.watch(localeProvider);

    return Scaffold(
      backgroundColor: AppTheme.backgroundColor,
      appBar: AppBar(
        title: Text(AppStrings.get(isUrdu, 'offline_maps')),
        actions: [
          IconButton(
            tooltip: 'Refresh packages & storage',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: state.isDownloading ? null : controller.refresh,
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            return RefreshIndicator(
              color: AppTheme.pakistanGreen,
              onRefresh: controller.refresh,
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(AppTheme.spacingMedium),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_mapboxAccessToken.isEmpty) ...[
                          _buildNoticeBanner(
                            icon: Icons.vpn_key_off_rounded,
                            color: AppTheme.warningColor,
                            message:
                                'Mapbox ACCESS_TOKEN is missing. Launch with --dart-define=ACCESS_TOKEN=pk.your_token to download packages.',
                          ),
                          const SizedBox(height: AppTheme.spacingMedium),
                        ],
                        if (state.errorMessage != null) ...[
                          _buildNoticeBanner(
                            icon: Icons.error_outline_rounded,
                            color: AppTheme.errorColor,
                            message: state.errorMessage!,
                          ),
                          const SizedBox(height: AppTheme.spacingMedium),
                        ],
                        if (state.infoMessage != null) ...[
                          _buildNoticeBanner(
                            icon: Icons.check_circle_outline_rounded,
                            color: AppTheme.pakistanGreen,
                            message: state.infoMessage!,
                          ),
                          const SizedBox(height: AppTheme.spacingMedium),
                        ],
                        _buildAreaSelectionCard(
                          state: state,
                          controller: controller,
                          isUrdu: isUrdu,
                        ),
                        const SizedBox(height: AppTheme.spacingMedium),
                        _buildPackageReviewCard(
                          state: state,
                          controller: controller,
                          isUrdu: isUrdu,
                        ),
                        const SizedBox(height: AppTheme.spacingLarge),
                        _buildSavedPackagesSection(
                          state: state,
                          controller: controller,
                          isUrdu: isUrdu,
                        ),
                        const SizedBox(height: AppTheme.spacingLarge),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildNoticeBanner({
    required IconData icon,
    required Color color,
    required String message,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: AppTheme.captionStyle.copyWith(
                color: AppTheme.textPrimary,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAreaSelectionCard({
    required OfflineMapState state,
    required OfflineMapController controller,
    required bool isUrdu,
  }) {
    final areasInProvince = state.packagesInSelectedProvince;
    final currentRegionExists = areasInProvince.any(
      (pkg) => pkg.spec.id == state.selectedRegionId,
    );
    final selectedRegionId = currentRegionExists
        ? state.selectedRegionId
        : (areasInProvince.isNotEmpty ? areasInProvince.first.spec.id : null);

    return Container(
      padding: const EdgeInsets.all(AppTheme.spacingMedium),
      decoration: BoxDecoration(
        color: AppTheme.surfaceColor,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
        boxShadow: AppTheme.premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.public_rounded,
                color: AppTheme.pakistanGreen,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  AppStrings.get(isUrdu, 'offline_maps_subtitle'),
                  style: AppTheme.bodyStyle.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppTheme.spacingMedium),
          _buildDropdownField(
            label: AppStrings.get(isUrdu, 'select_province'),
            value: state.selectedProvince,
            items: state.provinces
                .map(
                  (province) => DropdownMenuItem<String>(
                    value: province,
                    child: Text(province, overflow: TextOverflow.ellipsis),
                  ),
                )
                .toList(),
            onChanged: state.isDownloading
                ? null
                : (val) {
                    if (val != null) controller.selectProvince(val);
                  },
          ),
          const SizedBox(height: 12),
          _buildDropdownField(
            label: AppStrings.get(isUrdu, 'select_city_area'),
            value: selectedRegionId,
            items: areasInProvince
                .map(
                  (pkg) => DropdownMenuItem<String>(
                    value: pkg.spec.id,
                    child: Text(
                      pkg.spec.displayTitle,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                )
                .toList(),
            onChanged: state.isDownloading
                ? null
                : (val) {
                    if (val != null) controller.selectRegion(val);
                  },
          ),
        ],
      ),
    );
  }

  Widget _buildDropdownField({
    required String label,
    required String? value,
    required List<DropdownMenuItem<String>> items,
    required ValueChanged<String?>? onChanged,
  }) {
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        labelStyle: AppTheme.captionStyle.copyWith(
          color: AppTheme.pakistanGreen,
          fontWeight: FontWeight.w600,
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 10,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
          borderSide: BorderSide(
            color: AppTheme.textSecondary.withValues(alpha: 0.25),
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
          borderSide: BorderSide(
            color: AppTheme.textSecondary.withValues(alpha: 0.25),
          ),
        ),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          isExpanded: true,
          isDense: true,
          items: items,
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _buildPackageReviewCard({
    required OfflineMapState state,
    required OfflineMapController controller,
    required bool isUrdu,
  }) {
    final pkg = state.selectedPackage;
    final spec = pkg.spec;
    final storage = state.storageInfo;
    final hasLowStorage =
        storage != null &&
        storage.availableBytes > 0 &&
        !storage.canFitDownload(spec.estimatedTotalBytes);

    final active = state.activeDownload;
    final showProgressForSelected =
        active != null &&
        (active.packageId == spec.id || active.isActive);

    return Container(
      padding: const EdgeInsets.all(AppTheme.spacingMedium),
      decoration: BoxDecoration(
        color: AppTheme.surfaceColor,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
        boxShadow: AppTheme.premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 2),
                child: Icon(
                  Icons.layers_rounded,
                  color: AppTheme.pakistanGreen,
                  size: 20,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  spec.displayTitle,
                  style: AppTheme.titleStyle.copyWith(fontSize: 16),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: _buildCoverageChip(pkg.coverageStatus, isUrdu),
          ),
          const SizedBox(height: 6),
          Text(
            '${spec.province} • Zoom ${spec.minZoom}–${spec.maxZoom} • Est. ~${spec.estimatedTotalMb.toStringAsFixed(1)} MB total',
            style: AppTheme.captionStyle.copyWith(fontSize: 12),
          ),
          const SizedBox(height: 12),
          Text(
            AppStrings.get(isUrdu, 'package_contents'),
            style: AppTheme.captionStyle.copyWith(
              fontWeight: FontWeight.bold,
              color: AppTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          _buildContentLayerRow(
            icon: Icons.map_rounded,
            color: AppTheme.pakistanGreen,
            title: AppStrings.get(isUrdu, 'visual_map_tiles'),
            detail: 'Included (~${spec.estimatedMapMb.toStringAsFixed(1)} MB)',
          ),
          const SizedBox(height: 6),
          _buildContentLayerRow(
            icon: Icons.alt_route_rounded,
            color: AppTheme.pakistanGreen,
            title: AppStrings.get(isUrdu, 'navigation_routing_data'),
            detail:
                'Included (~${spec.estimatedRoutingMb.toStringAsFixed(1)} MB)',
          ),
          const SizedBox(height: 6),
          _buildContentLayerRow(
            icon: Icons.search_off_rounded,
            color: AppTheme.warningColor,
            title: AppStrings.get(isUrdu, 'offline_search_geocoding'),
            detail: AppStrings.get(isUrdu, 'offline_search_unavailable'),
          ),
          const SizedBox(height: 12),
          const Divider(height: 1),
          const SizedBox(height: 10),
          _buildStorageRow(storage, spec, hasLowStorage, isUrdu),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            activeTrackColor: AppTheme.pakistanGreen,
            title: Text(
              AppStrings.get(isUrdu, 'wifi_only_download'),
              style: AppTheme.bodyStyle.copyWith(fontSize: 14),
            ),
            subtitle: Text(
              state.wifiOnly
                  ? 'Cellular data blocked (DISALLOW_EXPENSIVE)'
                  : 'Allows Wi-Fi or mobile data',
              style: AppTheme.captionStyle.copyWith(fontSize: 11.5),
            ),
            value: state.wifiOnly,
            onChanged: state.isDownloading ? null : controller.setWifiOnly,
          ),
          if (showProgressForSelected) ...[
            const SizedBox(height: 8),
            _buildActiveDownloadPanel(active, controller, isUrdu),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                onPressed:
                    (state.isDownloading ||
                        state.isLoading ||
                        hasLowStorage ||
                        _mapboxAccessToken.isEmpty)
                    ? null
                    : controller.downloadSelectedPackage,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.pakistanGreen,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                ),
                icon: Icon(
                  pkg.isInstalled
                      ? Icons.sync_rounded
                      : Icons.download_for_offline_rounded,
                  size: 18,
                ),
                label: Text(
                  state.isDownloading
                      ? 'Downloading...'
                      : (pkg.isInstalled
                            ? '${AppStrings.get(isUrdu, 'update')} (~${spec.estimatedTotalMb.toStringAsFixed(0)} MB)'
                            : '${AppStrings.get(isUrdu, 'download_map')} (~${spec.estimatedTotalMb.toStringAsFixed(0)} MB)'),
                ),
              ),
              if (state.isDownloading)
                OutlinedButton.icon(
                  onPressed: controller.cancelDownload,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.warningColor,
                    side: BorderSide(
                      color: AppTheme.warningColor.withValues(alpha: 0.6),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                  ),
                  icon: const Icon(Icons.close_rounded, size: 18),
                  label: Text(AppStrings.get(isUrdu, 'cancel')),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildContentLayerRow({
    required IconData icon,
    required Color color,
    required String title,
    required String detail,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: color, size: 18),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: AppTheme.captionStyle.copyWith(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                detail,
                style: AppTheme.captionStyle.copyWith(fontSize: 11.5),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStorageRow(
    DeviceStorageInfo? storage,
    OfflineRegionSpec spec,
    bool hasLowStorage,
    bool isUrdu,
  ) {
    final String storageLabel;
    if (storage == null || storage.availableBytes <= 0) {
      storageLabel = 'Checking available internal storage...';
    } else {
      storageLabel =
          '${storage.availableGb.toStringAsFixed(2)} GB free (${storage.availableMb.toStringAsFixed(0)} MB)';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              hasLowStorage
                  ? Icons.warning_amber_rounded
                  : Icons.storage_rounded,
              size: 16,
              color: hasLowStorage
                  ? AppTheme.errorColor
                  : AppTheme.textSecondary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '${AppStrings.get(isUrdu, 'available_storage')}: $storageLabel',
                style: AppTheme.captionStyle.copyWith(
                  fontSize: 12,
                  color: hasLowStorage
                      ? AppTheme.errorColor
                      : AppTheme.textPrimary,
                  fontWeight: hasLowStorage ? FontWeight.bold : FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
        if (hasLowStorage) ...[
          const SizedBox(height: 4),
          Text(
            'Low storage: requires ~${spec.estimatedTotalMb.toStringAsFixed(0)} MB + 250 MB safety headroom.',
            style: AppTheme.captionStyle.copyWith(
              fontSize: 11.5,
              color: AppTheme.errorColor,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildActiveDownloadPanel(
    OfflineDownloadProgress progress,
    OfflineMapController controller,
    bool isUrdu,
  ) {
    final String stageTitle;
    switch (progress.stage) {
      case OfflineDownloadStage.checkingPreconditions:
        stageTitle = 'Checking Wi-Fi & internal storage...';
        break;
      case OfflineDownloadStage.downloadingStylePack:
        stageTitle = 'Downloading shared Mapbox style pack...';
        break;
      case OfflineDownloadStage.downloadingMapTiles:
        stageTitle = 'Downloading visual map tiles...';
        break;
      case OfflineDownloadStage.downloadingRoutingData:
        stageTitle = 'Downloading offline routing tiles...';
        break;
      case OfflineDownloadStage.completed:
        stageTitle = 'Download complete & verified.';
        break;
      case OfflineDownloadStage.canceled:
        stageTitle = progress.isUpdate
            ? 'Update canceled (existing package preserved).'
            : 'Download canceled.';
        break;
      case OfflineDownloadStage.failed:
        stageTitle = 'Download interrupted or failed.';
        break;
      case OfflineDownloadStage.idle:
        stageTitle = '';
        break;
    }

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.lightGreenSurface,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
        border: Border.all(
          color: AppTheme.pakistanGreen.withValues(alpha: 0.25),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            stageTitle,
            style: AppTheme.captionStyle.copyWith(
              color: AppTheme.secondaryColor,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          _buildProgressRow('Style Pack', progress.styleProgress),
          const SizedBox(height: 4),
          _buildProgressRow('Map Tiles', progress.mapTilesProgress),
          const SizedBox(height: 4),
          _buildProgressRow('Routing Data', progress.routingProgress),
          if (progress.stage == OfflineDownloadStage.failed ||
              progress.stage == OfflineDownloadStage.canceled) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: controller.retryLastOrSelectedDownload,
                icon: const Icon(Icons.replay_rounded, size: 16),
                label: Text(AppStrings.get(isUrdu, 'retry')),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildProgressRow(String label, double value) {
    return Row(
      children: [
        SizedBox(
          width: 110,
          child: Text(
            '$label ${(value * 100).round()}%',
            style: AppTheme.captionStyle.copyWith(fontSize: 11.5),
          ),
        ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: value.clamp(0.0, 1.0),
              minHeight: 6,
              backgroundColor: AppTheme.textSecondary.withValues(alpha: 0.15),
              valueColor: const AlwaysStoppedAnimation<Color>(
                AppTheme.pakistanGreen,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSavedPackagesSection({
    required OfflineMapState state,
    required OfflineMapController controller,
    required bool isUrdu,
  }) {
    final saved = state.savedPackages;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '${AppStrings.get(isUrdu, 'saved_packages')} (${saved.length})',
                style: AppTheme.titleStyle,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (saved.isEmpty)
          Container(
            padding: const EdgeInsets.all(AppTheme.spacingMedium),
            decoration: BoxDecoration(
              color: AppTheme.surfaceColor,
              borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
              boxShadow: AppTheme.premiumShadow,
            ),
            child: Text(
              'Offline navigation is not ready for this area. Download the required map before travelling.',
              style: AppTheme.captionStyle,
            ),
          )
        else
          for (final pkg in saved) ...[
            _buildSavedPackageCard(pkg, state, controller, isUrdu),
            const SizedBox(height: 10),
          ],
      ],
    );
  }

  Widget _buildSavedPackageCard(
    OfflineMapPackage pkg,
    OfflineMapState state,
    OfflineMapController controller,
    bool isUrdu,
  ) {
    final mapMb = (pkg.actualMapBytes / (1024 * 1024)).toStringAsFixed(2);
    final navMb = (pkg.actualRoutingBytes / (1024 * 1024)).toStringAsFixed(2);
    final totalMb = pkg.totalActualMb.toStringAsFixed(2);
    final updatedLabel = pkg.lastUpdatedUtc != null
        ? DateFormat('dd MMM yyyy, hh:mm a').format(pkg.lastUpdatedUtc!.toLocal())
        : 'Saved on device (TileStore verified)';

    return Container(
      padding: const EdgeInsets.all(AppTheme.spacingMedium),
      decoration: BoxDecoration(
        color: AppTheme.surfaceColor,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
        boxShadow: AppTheme.premiumShadow,
        border: Border.all(
          color: pkg.canCalculateOfflineRoute
              ? AppTheme.pakistanGreen.withValues(alpha: 0.25)
              : AppTheme.warningColor.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            pkg.spec.displayTitle,
            style: AppTheme.bodyStyle.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 2),
          Text(
            '${pkg.spec.province} • Zoom ${pkg.spec.minZoom}–${pkg.spec.maxZoom}',
            style: AppTheme.captionStyle.copyWith(fontSize: 12),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: _buildCoverageChip(pkg.coverageStatus, isUrdu),
          ),
          const SizedBox(height: 8),
          Text(
            'Size: $totalMb MB total (Map: $mapMb MB • Routing: $navMb MB)',
            style: AppTheme.captionStyle.copyWith(
              color: AppTheme.textPrimary,
              fontWeight: FontWeight.w500,
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'Offline Search: Not included (requires licensed offline search)',
            style: AppTheme.captionStyle.copyWith(fontSize: 11.5),
          ),
          const SizedBox(height: 2),
          Text(
            'Last updated: $updatedLabel',
            style: AppTheme.captionStyle.copyWith(fontSize: 11.5),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: (state.isDownloading || state.isLoading)
                    ? null
                    : () => controller.updatePackage(pkg.spec),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.pakistanGreen,
                  side: BorderSide(
                    color: AppTheme.pakistanGreen.withValues(alpha: 0.5),
                  ),
                ),
                icon: const Icon(Icons.sync_rounded, size: 17),
                label: Text(AppStrings.get(isUrdu, 'update')),
              ),
              OutlinedButton.icon(
                onPressed: (state.isDownloading || state.isLoading)
                    ? null
                    : () => _confirmDelete(pkg, controller, isUrdu),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.textPrimary,
                  side: BorderSide(
                    color: AppTheme.textSecondary.withValues(alpha: 0.35),
                  ),
                ),
                icon: const Icon(Icons.delete_outline_rounded, size: 17),
                label: Text(AppStrings.get(isUrdu, 'delete')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCoverageChip(OfflineCoverageStatus status, bool isUrdu) {
    final String label;
    final Color color;
    switch (status) {
      case OfflineCoverageStatus.mapAndRoutingReady:
        label = AppStrings.get(isUrdu, 'map_and_routing');
        color = AppTheme.pakistanGreen;
        break;
      case OfflineCoverageStatus.mapTilesOnly:
        label = AppStrings.get(isUrdu, 'map_tiles_only');
        color = AppTheme.warningColor;
        break;
      case OfflineCoverageStatus.routingOnly:
        label = 'Routing Data Only';
        color = AppTheme.warningColor;
        break;
      case OfflineCoverageStatus.notDownloaded:
        label = 'Not Downloaded';
        color = AppTheme.textSecondary;
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusPill),
      ),
      child: Text(
        label,
        style: AppTheme.captionStyle.copyWith(
          color: color,
          fontSize: 10.5,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  Future<void> _confirmDelete(
    OfflineMapPackage pkg,
    OfflineMapController controller,
    bool isUrdu,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Delete ${pkg.spec.city} package?'),
        content: Text(
          'This will remove downloaded map tiles and offline routing data for ${pkg.spec.displayTitle} (${pkg.totalActualMb.toStringAsFixed(1)} MB) from this phone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(AppStrings.get(isUrdu, 'cancel')),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.pakistanGreen,
              foregroundColor: Colors.white,
            ),
            child: Text(AppStrings.get(isUrdu, 'delete')),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await controller.deletePackage(pkg.spec);
    }
  }
}
