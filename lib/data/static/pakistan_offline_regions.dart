import '../../domain/models/offline_map_package.dart';

/// Curated Pakistan Province -> City/Area catalogue mapping human selection
/// to explicit geographic bounding polygons and calibrated size estimates.
class PakistanOfflineRegions {
  PakistanOfflineRegions._();

  static const List<OfflineRegionSpec> catalogue = <OfflineRegionSpec>[
    // Punjab
    OfflineRegionSpec(
      id: 'lahore_gulberg_modeltown_poc',
      province: 'Punjab',
      city: 'Lahore',
      areaName: 'Gulberg / Model Town (Verified Zone)',
      mapRegionId: 'lahore-gulberg-modeltown-poc',
      routingRegionId: 'lahore-gulberg-modeltown-routing-poc',
      minLng: 74.3050,
      minLat: 31.4650,
      maxLng: 74.3700,
      maxLat: 31.5300,
      minZoom: 11,
      maxZoom: 16,
      estimatedMapMb: 61.2,
      estimatedRoutingMb: 17.0,
    ),
    OfflineRegionSpec(
      id: 'lahore_greater_metro',
      province: 'Punjab',
      city: 'Lahore',
      areaName: 'Greater Lahore District (All Zones)',
      mapRegionId: 'rahbar-map-lahore-greater',
      routingRegionId: 'rahbar-nav-lahore-greater',
      minLng: 74.1400,
      minLat: 31.3200,
      maxLng: 74.5200,
      maxLat: 31.6600,
      minZoom: 10,
      maxZoom: 15,
      estimatedMapMb: 145.0,
      estimatedRoutingMb: 36.0,
    ),
    OfflineRegionSpec(
      id: 'kasur_district',
      province: 'Punjab',
      city: 'Kasur',
      areaName: 'Kasur / Pattoki / Chunian District',
      mapRegionId: 'rahbar-map-kasur-district',
      routingRegionId: 'rahbar-nav-kasur-district',
      minLng: 73.6000,
      minLat: 30.6500,
      maxLng: 74.6500,
      maxLat: 31.4500,
      minZoom: 10,
      maxZoom: 15,
      estimatedMapMb: 85.0,
      estimatedRoutingMb: 22.0,
    ),
    OfflineRegionSpec(
      id: 'sheikhupura_district',
      province: 'Punjab',
      city: 'Sheikhupura',
      areaName: 'Sheikhupura / Muridke / Ferozewala',
      mapRegionId: 'rahbar-map-sheikhupura-district',
      routingRegionId: 'rahbar-nav-sheikhupura-district',
      minLng: 73.6000,
      minLat: 31.4500,
      maxLng: 74.4500,
      maxLat: 32.0500,
      minZoom: 10,
      maxZoom: 15,
      estimatedMapMb: 80.0,
      estimatedRoutingMb: 20.0,
    ),
    OfflineRegionSpec(
      id: 'rawalpindi_saddar',
      province: 'Punjab',
      city: 'Rawalpindi',
      areaName: 'Saddar / Murree Rd Corridor',
      mapRegionId: 'rahbar-map-rawalpindi-saddar',
      routingRegionId: 'rahbar-nav-rawalpindi-saddar',
      minLng: 73.0100,
      minLat: 33.5700,
      maxLng: 73.1100,
      maxLat: 33.6600,
      minZoom: 11,
      maxZoom: 15,
      estimatedMapMb: 55.0,
      estimatedRoutingMb: 15.0,
    ),
    OfflineRegionSpec(
      id: 'faisalabad_city',
      province: 'Punjab',
      city: 'Faisalabad',
      areaName: 'City Center / Clock Tower',
      mapRegionId: 'rahbar-map-faisalabad-city',
      routingRegionId: 'rahbar-nav-faisalabad-city',
      minLng: 73.0400,
      minLat: 31.3800,
      maxLng: 73.1400,
      maxLat: 31.4600,
      minZoom: 11,
      maxZoom: 15,
      estimatedMapMb: 45.0,
      estimatedRoutingMb: 12.0,
    ),
    OfflineRegionSpec(
      id: 'multan_cantt',
      province: 'Punjab',
      city: 'Multan',
      areaName: 'Cantt / Bosan Rd',
      mapRegionId: 'rahbar-map-multan-cantt',
      routingRegionId: 'rahbar-nav-multan-cantt',
      minLng: 71.4200,
      minLat: 30.1600,
      maxLng: 71.5200,
      maxLat: 30.2500,
      minZoom: 11,
      maxZoom: 15,
      estimatedMapMb: 45.0,
      estimatedRoutingMb: 12.0,
    ),

    // Islamabad Capital Territory
    OfflineRegionSpec(
      id: 'islamabad_central',
      province: 'Islamabad Capital Territory',
      city: 'Islamabad',
      areaName: 'Sectors F/G & Blue Area',
      mapRegionId: 'rahbar-map-islamabad-central',
      routingRegionId: 'rahbar-nav-islamabad-central',
      minLng: 72.9900,
      minLat: 33.6600,
      maxLng: 73.1200,
      maxLat: 33.7500,
      minZoom: 11,
      maxZoom: 15,
      estimatedMapMb: 60.0,
      estimatedRoutingMb: 16.0,
    ),

    // Sindh
    OfflineRegionSpec(
      id: 'karachi_south_central',
      province: 'Sindh',
      city: 'Karachi',
      areaName: 'Clifton / Saddar / Shahrah-e-Faisal',
      mapRegionId: 'rahbar-map-karachi-central',
      routingRegionId: 'rahbar-nav-karachi-central',
      minLng: 66.9800,
      minLat: 24.8000,
      maxLng: 67.1200,
      maxLat: 24.9100,
      minZoom: 11,
      maxZoom: 15,
      estimatedMapMb: 85.0,
      estimatedRoutingMb: 22.0,
    ),
    OfflineRegionSpec(
      id: 'hyderabad_city',
      province: 'Sindh',
      city: 'Hyderabad',
      areaName: 'Latifabad / Qasimabad',
      mapRegionId: 'rahbar-map-hyderabad-city',
      routingRegionId: 'rahbar-nav-hyderabad-city',
      minLng: 68.3100,
      minLat: 25.3400,
      maxLng: 68.4100,
      maxLat: 25.4300,
      minZoom: 11,
      maxZoom: 15,
      estimatedMapMb: 45.0,
      estimatedRoutingMb: 12.0,
    ),

    // Khyber Pakhtunkhwa
    OfflineRegionSpec(
      id: 'peshawar_university_saddar',
      province: 'Khyber Pakhtunkhwa',
      city: 'Peshawar',
      areaName: 'University Town / Saddar',
      mapRegionId: 'rahbar-map-peshawar-town',
      routingRegionId: 'rahbar-nav-peshawar-town',
      minLng: 71.4600,
      minLat: 33.9700,
      maxLng: 71.5800,
      maxLat: 34.0400,
      minZoom: 11,
      maxZoom: 15,
      estimatedMapMb: 50.0,
      estimatedRoutingMb: 14.0,
    ),

    // Balochistan
    OfflineRegionSpec(
      id: 'quetta_central',
      province: 'Balochistan',
      city: 'Quetta',
      areaName: 'Jinnah Rd / Sariab Corridor',
      mapRegionId: 'rahbar-map-quetta-central',
      routingRegionId: 'rahbar-nav-quetta-central',
      minLng: 66.9600,
      minLat: 30.1400,
      maxLng: 67.0600,
      maxLat: 30.2300,
      minZoom: 11,
      maxZoom: 15,
      estimatedMapMb: 40.0,
      estimatedRoutingMb: 10.0,
    ),
  ];

  static List<String> get provinces {
    final seen = <String>{};
    return <String>[
      for (final item in catalogue)
        if (seen.add(item.province)) item.province,
    ];
  }

  static List<OfflineRegionSpec> areasForProvince(String province) {
    return catalogue.where((item) => item.province == province).toList();
  }

  static OfflineRegionSpec? findById(String id) {
    for (final item in catalogue) {
      if (item.id == id) return item;
    }
    return null;
  }
}
