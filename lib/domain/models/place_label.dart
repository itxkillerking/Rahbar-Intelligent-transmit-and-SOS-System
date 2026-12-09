enum PlaceLabelSource {
  temporaryDisplay('temporary_display'),
  permanentMapbox('permanent_mapbox'),
  osmNominatim('osm_nominatim'),
  offlineSearch('offline_search'),
  approvedDataset('approved_dataset'),
  unresolved('unresolved');

  final String dbValue;
  const PlaceLabelSource(this.dbValue);

  static PlaceLabelSource fromDbValue(String value) {
    if (value == 'offline_geonames') {
      return PlaceLabelSource.approvedDataset;
    }
    for (final source in PlaceLabelSource.values) {
      if (source.dbValue == value) return source;
    }
    return PlaceLabelSource.unresolved;
  }
}

class ResolvedPlaceLabel {
  final String? displayLabel;
  final String? neighborhood;
  final String? city;
  final String? region;
  final String? country;
  final String? featureType;
  final PlaceLabelSource source;
  final DateTime? resolvedAtUtc;

  const ResolvedPlaceLabel({
    this.displayLabel,
    this.neighborhood,
    this.city,
    this.region,
    this.country,
    this.featureType,
    required this.source,
    this.resolvedAtUtc,
  });

  const ResolvedPlaceLabel.unresolved({this.resolvedAtUtc})
      : displayLabel = null,
        neighborhood = null,
        city = null,
        region = null,
        country = null,
        featureType = null,
        source = PlaceLabelSource.unresolved;

  bool get isResolved =>
      displayLabel != null && displayLabel!.trim().isNotEmpty;

  /// Enforces Mapbox licensing and offline dataset storage rules:
  /// temporary online display results are strictly ephemeral in memory and must
  /// never be persisted into SQLite or cloud storage.
  bool get canPersistToDatabase =>
      isResolved &&
      source != PlaceLabelSource.temporaryDisplay &&
      source != PlaceLabelSource.unresolved;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ResolvedPlaceLabel &&
          runtimeType == other.runtimeType &&
          displayLabel == other.displayLabel &&
          neighborhood == other.neighborhood &&
          city == other.city &&
          region == other.region &&
          country == other.country &&
          featureType == other.featureType &&
          source == other.source &&
          resolvedAtUtc == other.resolvedAtUtc;

  @override
  int get hashCode => Object.hash(
        displayLabel,
        neighborhood,
        city,
        region,
        country,
        featureType,
        source,
        resolvedAtUtc,
      );
}
