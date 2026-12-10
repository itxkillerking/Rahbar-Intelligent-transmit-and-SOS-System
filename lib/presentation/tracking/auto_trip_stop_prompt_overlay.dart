import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/auto_trip_coordinator.dart';
import '../../application/locale_controller.dart';
import '../../core/theme/app_theme.dart';
import '../../domain/models/auto_trip_state.dart';

/// Declarative, bottom-anchored prompt shown when Smart Auto-Trip detects
/// >= 5 minutes stationary dwell. Automatically dismisses whenever
/// `isStopPromptVisible` becomes false (e.g., early movement or SOS lock)
/// without calling `Navigator.pop`.
class AutoTripStopPromptOverlay extends ConsumerStatefulWidget {
  const AutoTripStopPromptOverlay({super.key});

  @override
  ConsumerState<AutoTripStopPromptOverlay> createState() =>
      _AutoTripStopPromptOverlayState();
}

class _AutoTripStopPromptOverlayState
    extends ConsumerState<AutoTripStopPromptOverlay> {
  static const int _minWaitMinutes = 5;
  static const int _maxWaitMinutes = 240;

  final TextEditingController _customMinutesController =
      TextEditingController();
  String? _validationError;

  @override
  void dispose() {
    _customMinutesController.dispose();
    super.dispose();
  }

  void _submitCustomWait(bool isUrdu) {
    final parsed = int.tryParse(_customMinutesController.text.trim());
    if (parsed == null ||
        parsed < _minWaitMinutes ||
        parsed > _maxWaitMinutes) {
      setState(() {
        _validationError =
            AppStrings.get(isUrdu, 'auto_trip_custom_wait_error');
      });
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _validationError = null;
      _customMinutesController.clear();
    });
    ref
        .read(autoTripCoordinatorProvider.notifier)
        .selectStillOutWait(Duration(minutes: parsed));
  }

  @override
  Widget build(BuildContext context) {
    final isVisible = ref.watch(
      autoTripCoordinatorProvider.select(
        (s) => s.isStopPromptVisible && !s.snapshot.isSosLocked,
      ),
    );
    final isUrdu = ref.watch(localeProvider);

    ref.listen<AutoTripCoordinatorState>(
      autoTripCoordinatorProvider,
      (prev, next) {
        if ((prev?.isStopPromptVisible ?? false) &&
            !next.isStopPromptVisible &&
            (_validationError != null ||
                _customMinutesController.text.isNotEmpty)) {
          setState(() {
            _validationError = null;
            _customMinutesController.clear();
          });
        }
      },
    );

    return IgnorePointer(
      ignoring: !isVisible,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        child: !isVisible
            ? const SizedBox.shrink()
            : SizedBox.expand(
                key: const ValueKey('auto_trip_stop_prompt_visible'),
                child: Material(
                  color: Colors.black.withValues(alpha: 0.36),
                  child: SafeArea(
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          AppTheme.spacingMedium,
                          AppTheme.spacingMedium,
                          AppTheme.spacingMedium,
                          MediaQuery.viewInsetsOf(context).bottom +
                              AppTheme.spacingMedium,
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 460),
                          child: SingleChildScrollView(
                            child: Container(
                              padding:
                                  const EdgeInsets.all(AppTheme.spacingLarge),
                              decoration: BoxDecoration(
                                color: AppTheme.surfaceColor,
                                borderRadius: BorderRadius.circular(
                                  AppTheme.cornerRadiusLg,
                                ),
                                border: Border.all(
                                  color: AppTheme.pakistanGreen.withValues(
                                    alpha: 0.22,
                                  ),
                                ),
                                boxShadow: AppTheme.premiumShadow,
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.all(10),
                                        decoration: BoxDecoration(
                                          color: AppTheme.lightGreenSurface,
                                          borderRadius: BorderRadius.circular(
                                            AppTheme.cornerRadiusSm,
                                          ),
                                        ),
                                        child: const Icon(
                                          Icons.home_work_outlined,
                                          color: AppTheme.pakistanGreen,
                                          size: 22,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(
                                          AppStrings.get(
                                            isUrdu,
                                            'auto_trip_stop_title',
                                          ),
                                          style: AppTheme.titleStyle.copyWith(
                                            fontSize: 17,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    AppStrings.get(
                                      isUrdu,
                                      'auto_trip_stop_subtitle',
                                    ),
                                    style: AppTheme.captionStyle.copyWith(
                                      fontSize: 13,
                                      height: 1.35,
                                    ),
                                  ),
                                  const SizedBox(height: 16),
                                  ElevatedButton.icon(
                                    onPressed: () {
                                      ref
                                          .read(
                                            autoTripCoordinatorProvider
                                                .notifier,
                                          )
                                          .confirmArrivedHome();
                                    },
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: AppTheme.pakistanGreen,
                                      foregroundColor: Colors.white,
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 13,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(
                                          AppTheme.cornerRadiusMd,
                                        ),
                                      ),
                                    ),
                                    icon: const Icon(
                                      Icons.check_circle_outline_rounded,
                                      size: 19,
                                    ),
                                    label: Text(
                                      AppStrings.get(
                                        isUrdu,
                                        'auto_trip_im_home_btn',
                                      ),
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 14,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  Text(
                                    AppStrings.get(
                                      isUrdu,
                                      'auto_trip_still_out_label',
                                    ),
                                    style: AppTheme.captionStyle.copyWith(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      _WaitPresetChip(
                                        label: AppStrings.get(
                                          isUrdu,
                                          'auto_trip_wait_15',
                                        ),
                                        onTap: () => ref
                                            .read(
                                              autoTripCoordinatorProvider
                                                  .notifier,
                                            )
                                            .selectStillOutWait(
                                              const Duration(minutes: 15),
                                            ),
                                      ),
                                      _WaitPresetChip(
                                        label: AppStrings.get(
                                          isUrdu,
                                          'auto_trip_wait_30',
                                        ),
                                        onTap: () => ref
                                            .read(
                                              autoTripCoordinatorProvider
                                                  .notifier,
                                            )
                                            .selectStillOutWait(
                                              const Duration(minutes: 30),
                                            ),
                                      ),
                                      _WaitPresetChip(
                                        label: AppStrings.get(
                                          isUrdu,
                                          'auto_trip_wait_60',
                                        ),
                                        onTap: () => ref
                                            .read(
                                              autoTripCoordinatorProvider
                                                  .notifier,
                                            )
                                            .selectStillOutWait(
                                              const Duration(minutes: 60),
                                            ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          key: const ValueKey(
                                            'auto_trip_custom_wait_field',
                                          ),
                                          controller: _customMinutesController,
                                          keyboardType: TextInputType.number,
                                          decoration: InputDecoration(
                                            isDense: true,
                                            hintText: AppStrings.get(
                                              isUrdu,
                                              'auto_trip_custom_wait_hint',
                                            ),
                                            contentPadding:
                                                const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 10,
                                            ),
                                            border: OutlineInputBorder(
                                              borderRadius:
                                                  BorderRadius.circular(
                                                AppTheme.cornerRadiusSm,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      OutlinedButton(
                                        onPressed: () =>
                                            _submitCustomWait(isUrdu),
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor:
                                              AppTheme.pakistanGreen,
                                          side: BorderSide(
                                            color: AppTheme.pakistanGreen
                                                .withValues(alpha: 0.4),
                                          ),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 11,
                                          ),
                                        ),
                                        child: Text(
                                          AppStrings.get(
                                            isUrdu,
                                            'auto_trip_set_wait_btn',
                                          ),
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 12.5,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (_validationError != null) ...[
                                    const SizedBox(height: 6),
                                    Text(
                                      _validationError!,
                                      style: const TextStyle(
                                        color: AppTheme.errorColor,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}

class _WaitPresetChip extends StatelessWidget {
  final String label;
  final VoidCallback onTap;

  const _WaitPresetChip({
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      label: Text(
        label,
        style: const TextStyle(
          color: AppTheme.pakistanGreen,
          fontWeight: FontWeight.w700,
          fontSize: 12.5,
        ),
      ),
      backgroundColor: AppTheme.lightGreenSurface,
      side: BorderSide(
        color: AppTheme.pakistanGreen.withValues(alpha: 0.25),
      ),
      onPressed: onTap,
    );
  }
}

/// Compact minimalist status pill shown on Home only while an auto-trip is
/// actively recording, waiting on a user-chosen timer, or permanently SOS-locked.
class AutoTripStatusPill extends ConsumerWidget {
  const AutoTripStatusPill({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pillState = ref.watch(
      autoTripCoordinatorProvider.select(
        (s) => (
          isRecording: s.isAutoTripRecording,
          isSosLocked: s.snapshot.isSosLocked,
          phase: s.snapshot.phase,
          waitUntilUtc: s.waitUntilUtc,
        ),
      ),
    );
    final isUrdu = ref.watch(localeProvider);

    if (!pillState.isRecording) {
      return const SizedBox.shrink();
    }

    final Color bg;
    final Color border;
    final Color fg;
    final IconData icon;
    final String text;

    if (pillState.isSosLocked) {
      bg = AppTheme.primaryColor.withValues(alpha: 0.08);
      border = AppTheme.primaryColor.withValues(alpha: 0.35);
      fg = AppTheme.primaryColor;
      icon = Icons.lock_rounded;
      text = AppStrings.get(isUrdu, 'auto_trip_status_sos_locked');
    } else if (pillState.phase == AutoTripPhase.waiting &&
        pillState.waitUntilUtc != null) {
      final local = pillState.waitUntilUtc!.toLocal();
      final hh = local.hour.toString().padLeft(2, '0');
      final mm = local.minute.toString().padLeft(2, '0');
      bg = const Color(0xFFFFFBEB);
      border = AppTheme.warningColor.withValues(alpha: 0.35);
      fg = const Color(0xFF92400E);
      icon = Icons.schedule_rounded;
      text =
          '${AppStrings.get(isUrdu, 'auto_trip_status_waiting_prefix')} $hh:$mm';
    } else {
      bg = AppTheme.lightGreenSurface;
      border = AppTheme.pakistanGreen.withValues(alpha: 0.28);
      fg = AppTheme.pakistanGreen;
      icon = Icons.route_rounded;
      text = AppStrings.get(isUrdu, 'auto_trip_status_active');
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: AppTheme.spacingMedium),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppTheme.cornerRadiusPill),
          border: Border.all(color: border),
        ),
        child: Row(
          children: [
            Icon(icon, size: 16, color: fg),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: fg,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
