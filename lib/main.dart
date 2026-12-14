import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';

import 'package:rahbar/app/auth_gate.dart';
import 'core/theme/app_theme.dart';
import 'package:rahbar/services/hardware/hardware_emergency_trigger_service.dart';
import 'package:rahbar/services/widgets/widget_communication_service.dart';
import 'package:rahbar/application/auto_trip_coordinator.dart';
import 'package:rahbar/application/guardian_offline_sms_controller.dart';
import 'package:rahbar/application/locale_controller.dart';
import 'package:rahbar/application/offline_map_controller.dart';
import 'package:rahbar/application/offline_sos_sms_coordinator.dart';
import 'package:rahbar/application/providers.dart';
import 'package:rahbar/application/sos_alert_controller.dart';
import 'package:rahbar/application/startup_hydration.dart';
import 'package:rahbar/application/telemetry_controller.dart';

const String _mapboxAccessToken = String.fromEnvironment('ACCESS_TOKEN');

final GlobalKey<NavigatorState> globalNavigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Firebase.initializeApp();
  } catch (e) {
    debugPrint('Firebase skipped/unavailable (google-services.json missing?): $e');
  }
  if (_mapboxAccessToken.isNotEmpty) {
    MapboxOptions.setAccessToken(_mapboxAccessToken);
  }
  final startup = await StartupHydrator.preload(deferNonCriticalWork: true);
  final container = ProviderContainer(
    overrides: startup.buildProviderOverrides(),
  );
  // Eagerly initialize background listeners
  container.read(hardwareEmergencyTriggerServiceProvider);
  container.read(widgetCommunicationServiceProvider);
  container.read(offlineSosSmsCoordinatorProvider);
  container.read(guardianOfflineSmsControllerProvider);
  container.read(telemetryControllerProvider);
  container.read(autoTripCoordinatorProvider);
  container.read(sosAlertControllerProvider);

  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const RahbarApp(),
    ),
  );

  // Defer heavy gazetteer parsing and offline TileStore scanning off Frame 1.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(container.read(offlinePakistanGazetteerProvider).ensureLoaded());
    unawaited(container.read(offlineMapControllerProvider.notifier).ensureInitialized());
  });
}

class RahbarApp extends ConsumerWidget {
  const RahbarApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final _ = ref.watch(localeProvider);
    
    return MaterialApp(
      title: 'RAHBAR',
      navigatorKey: globalNavigatorKey,
      theme: AppTheme.lightTheme,
      home: const AuthGate(),
      debugShowCheckedModeBanner: false,
    );
  }
}
