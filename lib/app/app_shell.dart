import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rahbar/application/guardian_controller.dart';
import 'package:rahbar/application/navigation_controller.dart';
import 'package:rahbar/data/services/sos_alert_bridge.dart';
import 'package:rahbar/presentation/guardians/guardian_live_viewer_screen.dart';

import 'package:rahbar/presentation/home/home_screen.dart';
import 'package:rahbar/presentation/tracking/tracking_screen.dart';
import 'package:rahbar/presentation/guardians/guardian_screen.dart';
import 'package:rahbar/presentation/settings/settings_screen.dart';
import 'package:rahbar/presentation/tracking/auto_trip_stop_prompt_overlay.dart';
import 'package:rahbar/presentation/shared/components/floating_bottom_navigation.dart';
import 'package:rahbar/presentation/shared/components/authenticated_drawer.dart';

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  StreamSubscription<WardNavigationTarget>? _alertNavSub;
  String? _lastNavigatedWardId;
  DateTime? _lastNavigatedAt;

  // Only primary destinations are kept in the IndexedStack
  final List<Widget> _screens = const [
    HomeScreen(),
    TrackingScreen(),
    GuardianScreen(),
    SettingsScreen(),
  ];

  @override
  void initState() {
    super.initState();
    final bridge = ref.read(sosAlertBridgeProvider);
    _alertNavSub = bridge.onOpenWardLiveViewer.listen(_openWardLiveViewer);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_consumePendingAlertNavigation());
    });
  }

  Future<void> _consumePendingAlertNavigation() async {
    final pending = await ref
        .read(sosAlertBridgeProvider)
        .getPendingAlertNavigation();
    if (!mounted || pending == null) return;
    _openWardLiveViewer(pending);
  }

  void _openWardLiveViewer(WardNavigationTarget target) {
    if (!mounted || target.wardId.isEmpty) return;
    final now = DateTime.now();
    if (_lastNavigatedWardId == target.wardId &&
        _lastNavigatedAt != null &&
        now.difference(_lastNavigatedAt!) < const Duration(seconds: 2)) {
      return;
    }
    _lastNavigatedWardId = target.wardId;
    _lastNavigatedAt = now;

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => GuardianLiveViewerScreen(
          wardUserId: target.wardId,
          wardName: target.wardName,
          relationship: target.wardLabel.isNotEmpty
              ? target.wardLabel
              : 'Protected Member',
        ),
      ),
    );
  }

  @override
  void dispose() {
    unawaited(_alertNavSub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final currentIndex = ref.watch(appShellIndexProvider);
    final isKeyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;

    return Scaffold(
      extendBody: true, // Allows background to extend behind the floating nav
      drawer: const AuthenticatedDrawer(),
      body: Stack(
        children: [
          IndexedStack(
            index: currentIndex,
            children: _screens,
          ),
          if (!isKeyboardVisible)
            Align(
              alignment: Alignment.bottomCenter,
              child: FloatingBottomNavigation(
                currentIndex: currentIndex,
                onTap: (index) {
                  ref.read(appShellIndexProvider.notifier).state = index;
                  if (index == 2 && ref.exists(guardianControllerProvider)) {
                    unawaited(
                      ref
                          .read(guardianControllerProvider.notifier)
                          .loadOverview(silent: true),
                    );
                  }
                },
              ),
            ),
          const Positioned.fill(
            child: AutoTripStopPromptOverlay(),
          ),
        ],
      ),
    );
  }
}

