import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';

import 'package:rahbar/app/auth_gate.dart';
import 'core/theme/app_theme.dart';
import 'package:rahbar/services/hardware/hardware_emergency_trigger_service.dart';
import 'package:rahbar/services/widgets/widget_communication_service.dart';
import 'package:rahbar/application/locale_controller.dart';

const String _mapboxAccessToken = String.fromEnvironment('ACCESS_TOKEN');

final GlobalKey<NavigatorState> globalNavigatorKey = GlobalKey<NavigatorState>();

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (_mapboxAccessToken.isNotEmpty) {
    MapboxOptions.setAccessToken(_mapboxAccessToken);
  }
  final container = ProviderContainer();
  // Eagerly initialize background listeners
  container.read(hardwareEmergencyTriggerServiceProvider);
  container.read(widgetCommunicationServiceProvider);

  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const RahbarApp(),
    ),
  );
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
