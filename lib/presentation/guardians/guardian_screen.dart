import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/auth/auth_controller.dart';
import '../../application/guardian_controller.dart';
import '../../application/guardian_offline_sms_controller.dart';
import '../../application/locale_controller.dart';
import '../../application/navigation_controller.dart';
import '../../application/sos_alert_controller.dart';
import '../../application/providers.dart';
import '../../core/theme/app_theme.dart';
import '../../domain/models/guardian.dart';
import '../shared/components/premium_header.dart';
import '../shared/widgets/status_chip.dart';
import 'guardian_live_viewer_screen.dart';

class GuardianScreen extends ConsumerStatefulWidget {
  final void Function(GuardianLinkItem ward)? onOpenWardLiveMap;

  const GuardianScreen({
    super.key,
    this.onOpenWardLiveMap,
  });

  @override
  ConsumerState<GuardianScreen> createState() => _GuardianScreenState();
}

Future<void> showActionLoadingDialog(BuildContext context, String message) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    useRootNavigator: true,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
        ),
        content: Row(
          children: [
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2.5,
                color: AppTheme.pakistanGreen,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                message,
                style: AppTheme.bodyStyle.copyWith(fontSize: 14),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

Future<void> showActionResultDialog(
  BuildContext context, {
  required bool success,
  required String title,
  required String message,
}) {
  return showDialog<void>(
    context: context,
    useRootNavigator: true,
    builder: (dialogCtx) => AlertDialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
      ),
      title: Row(
        children: [
          Icon(
            success ? Icons.check_circle_rounded : Icons.error_outline_rounded,
            color: success ? AppTheme.pakistanGreen : AppTheme.errorColor,
            size: 24,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              style: AppTheme.titleStyle.copyWith(fontSize: 16),
            ),
          ),
        ],
      ),
      content: Text(
        message,
        style: AppTheme.bodyStyle.copyWith(fontSize: 13.5),
      ),
      actions: [
        ElevatedButton(
          onPressed: () => Navigator.of(dialogCtx).pop(),
          style: ElevatedButton.styleFrom(
            backgroundColor:
                success ? AppTheme.pakistanGreen : AppTheme.errorColor,
            foregroundColor: Colors.white,
          ),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

class _GuardianScreenState extends ConsumerState<GuardianScreen>
    with WidgetsBindingObserver {
  static const int _maxConnections = 5;
  int _selectedTabIndex = 0;
  bool? _hasSmsPermissions;
  bool _isRequestingSmsPerms = false;
  Timer? _pendingPollTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_checkSmsPermissions());
      if (ref.exists(authControllerProvider)) {
        final authState = ref.read(authControllerProvider);
        if ((authState.profile?.rahbarAccountNumber ?? '').trim().isEmpty &&
            authState.status == AuthState.authenticated) {
          unawaited(ref.read(authControllerProvider.notifier).loadProfile());
        }
      }
      final gState = ref.read(guardianControllerProvider);
      if (gState.overview == null && !gState.isLoading) {
        unawaited(ref.read(guardianControllerProvider.notifier).loadOverview());
      }
    });
    _pendingPollTimer = Timer.periodic(
      const Duration(seconds: 10),
      _onPendingPollTick,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pendingPollTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      unawaited(
        ref.read(guardianControllerProvider.notifier).loadOverview(silent: true),
      );
      unawaited(
        ref.read(sosAlertControllerProvider.notifier).refreshPermissions(),
      );
    }
  }

  void _onPendingPollTick(Timer _) {
    if (!mounted) return;
    final currentTab = ref.read(appShellIndexProvider);
    // Standalone GuardianScreen (e.g. pushed directly or in widget tests) has
    // appShellIndexProvider at 0; in AppShell, Guardians is index 2.
    if (currentTab != 2 && currentTab != 0) return;
    final gState = ref.read(guardianControllerProvider);
    final hasPending =
        gState.myGuardians.any((g) => g.isPending) ||
        gState.incomingRequests.isNotEmpty;
    if (hasPending && !gState.isLoading && !gState.isSubmitting) {
      unawaited(
        ref.read(guardianControllerProvider.notifier).loadOverview(silent: true),
      );
    }
  }

  Future<bool> _runWithFeedbackDialog({
    required String loadingMessage,
    required Future<bool> Function() action,
    required String successTitle,
    required String successMessage,
    required String errorTitle,
  }) async {
    final rootNav = Navigator.of(context, rootNavigator: true);
    unawaited(showActionLoadingDialog(context, loadingMessage));
    bool ok = false;
    try {
      ok = await action();
    } finally {
      if (rootNav.mounted && rootNav.canPop()) {
        rootNav.pop();
      }
    }
    if (!mounted) return ok;
    final err = ref.read(guardianControllerProvider).error;
    await showActionResultDialog(
      context,
      success: ok,
      title: ok ? successTitle : errorTitle,
      message: ok
          ? successMessage
          : (err ?? 'Unable to complete action. Please try again.'),
    );
    return ok;
  }

  Future<void> _checkSmsPermissions() async {
    final granted =
        await ref.read(offlineSmsGatewayProvider).hasSmsPermissions();
    if (!mounted) return;
    setState(() {
      _hasSmsPermissions = granted;
    });
  }

  Future<void> _requestSmsPermissions(bool isUrdu) async {
    if (_isRequestingSmsPerms) return;
    setState(() {
      _isRequestingSmsPerms = true;
    });
    final granted =
        await ref.read(offlineSmsGatewayProvider).requestSmsPermissions();
    if (!mounted) return;
    setState(() {
      _hasSmsPermissions = granted;
      _isRequestingSmsPerms = false;
    });
    if (!granted) {
      _showFeedback(
        AppStrings.get(isUrdu, 'offline_sms_perm_needed'),
        isError: true,
      );
    }
  }

  void _showFeedback(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? AppTheme.errorColor : AppTheme.pakistanGreen,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _copyAccountId(String accountId, bool isUrdu) async {
    if (accountId.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: accountId));
    _showFeedback(AppStrings.get(isUrdu, 'id_copied_notice'));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(appShellIndexProvider, (prev, next) {
      if (next == 2 && prev != 2 && mounted) {
        unawaited(
          ref.read(guardianControllerProvider.notifier).loadOverview(silent: true),
        );
      }
    });
    final guardianState = ref.watch(guardianControllerProvider);
    final activeOfflineWardKeys = ref.watch(
      guardianOfflineSmsControllerProvider.select((m) => m.keys.join('|')),
    );
    final profileAccountId = ref.watch(
      authControllerProvider.select(
        (s) => s.profile?.rahbarAccountNumber ?? '',
      ),
    );
    final effectiveAccountId = guardianState.myAccountNumber.trim().isNotEmpty
        ? guardianState.myAccountNumber.trim()
        : profileAccountId.trim();
    final offlineSmsWardIds = activeOfflineWardKeys.isEmpty
        ? const <String>{}
        : activeOfflineWardKeys.split('|').toSet();
    final isUrdu = ref.watch(localeProvider);
    final notifier = ref.read(guardianControllerProvider.notifier);
    final bottomPadding = MediaQuery.of(context).padding.bottom + 100.0;

    return Scaffold(
      backgroundColor: AppTheme.backgroundColor,
      body: RefreshIndicator(
        onRefresh: () async {
          await notifier.loadOverview();
          await _checkSmsPermissions();
          await ref
              .read(guardianOfflineSmsControllerProvider.notifier)
              .syncBufferedMessages();
        },
        color: AppTheme.pakistanGreen,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(
            parent: BouncingScrollPhysics(),
          ),
          padding: EdgeInsets.only(bottom: bottomPadding),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PremiumHeader(
                title: AppStrings.get(isUrdu, 'family_safety_title'),
                subtitle: AppStrings.get(isUrdu, 'family_safety_subtitle'),
                showProfileMenu: true,
                trailing: StatusChip(
                  label:
                      '${guardianState.myGuardians.where((g) => g.isAccepted).length} ${AppStrings.get(isUrdu, 'status_accepted')}',
                  type: StatusChipType.safe,
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppTheme.spacingMedium,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: AppTheme.spacingMedium),
                    _buildAccountIdCard(effectiveAccountId, guardianState.isLoading, isUrdu),
                    const SizedBox(height: AppTheme.spacingSmall),
                    _buildOfflineSmsPermissionCard(isUrdu),
                    _buildSosAlertPermissionBanner(),
                    if (guardianState.error != null) ...[
                      const SizedBox(height: AppTheme.spacingSmall),
                      _buildErrorBanner(
                        guardianState.error!,
                        isOfflineNotice: guardianState.isOfflineNotice,
                        isUrdu: isUrdu,
                        notifier: notifier,
                      ),
                    ],
                    const SizedBox(height: AppTheme.spacingMedium),
                    _buildTabSwitcher(guardianState, isUrdu),
                    const SizedBox(height: AppTheme.spacingLarge),
                    if (guardianState.isLoading && guardianState.overview == null)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 48),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (_selectedTabIndex == 0)
                      _buildMySafetyNetworkTab(guardianState, isUrdu, notifier)
                    else
                      _buildPeopleIProtectTab(
                        guardianState,
                        offlineSmsWardIds,
                        isUrdu,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAccountIdCard(
    String effectiveAccountId,
    bool isLoading,
    bool isUrdu,
  ) {
    final accountId = effectiveAccountId.isNotEmpty
        ? effectiveAccountId
        : (isLoading ? AppStrings.get(isUrdu, 'loading') : '—');

    return Container(
      padding: const EdgeInsets.all(AppTheme.spacingMedium),
      decoration: BoxDecoration(
        color: AppTheme.surfaceColor,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
        border: Border.all(
          color: AppTheme.pakistanGreen.withValues(alpha: 0.22),
        ),
        boxShadow: AppTheme.premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppTheme.lightGreenSurface,
                  borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
                ),
                child: const Icon(
                  Icons.verified_user_outlined,
                  color: AppTheme.pakistanGreen,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      AppStrings.get(isUrdu, 'my_rahbar_id'),
                      style: AppTheme.captionStyle.copyWith(fontSize: 12),
                    ),
                    const SizedBox(height: 2),
                    SelectableText(
                      accountId,
                      style: AppTheme.titleStyle.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.8,
                        color: AppTheme.pakistanGreen,
                      ),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: effectiveAccountId.isEmpty
                    ? null
                    : () => _copyAccountId(effectiveAccountId, isUrdu),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.pakistanGreen,
                  side: BorderSide(
                    color: AppTheme.pakistanGreen.withValues(alpha: 0.35),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                ),
                icon: const Icon(Icons.copy_rounded, size: 15),
                label: Text(
                  AppStrings.get(isUrdu, 'copy_id'),
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.lock_outline_rounded,
                size: 14,
                color: AppTheme.textSecondary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  AppStrings.get(isUrdu, 'guardian_privacy_note'),
                  style: AppTheme.captionStyle.copyWith(fontSize: 11.5),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildOfflineSmsPermissionCard(bool isUrdu) {
    final granted = _hasSmsPermissions ?? false;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: granted
            ? AppTheme.lightGreenSurface
            : const Color(0xFFFFFBEB),
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
        border: Border.all(
          color: granted
              ? AppTheme.pakistanGreen.withValues(alpha: 0.25)
              : AppTheme.warningColor.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: [
          Icon(
            granted ? Icons.mark_chat_read_outlined : Icons.sms_outlined,
            size: 18,
            color: granted ? AppTheme.pakistanGreen : const Color(0xFF92400E),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  AppStrings.get(isUrdu, 'offline_sms_perm_title'),
                  style: AppTheme.bodyStyle.copyWith(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: granted
                        ? AppTheme.pakistanGreen
                        : const Color(0xFF92400E),
                  ),
                ),
                Text(
                  granted
                      ? AppStrings.get(isUrdu, 'offline_sms_perm_ready')
                      : AppStrings.get(isUrdu, 'offline_sms_perm_needed'),
                  style: AppTheme.captionStyle.copyWith(fontSize: 11.5),
                ),
              ],
            ),
          ),
          if (!granted)
            TextButton(
              onPressed: _isRequestingSmsPerms
                  ? null
                  : () => _requestSmsPermissions(isUrdu),
              style: TextButton.styleFrom(
                foregroundColor: AppTheme.pakistanGreen,
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              child: Text(
                AppStrings.get(isUrdu, 'enable_sms_button'),
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 12.5,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSosAlertPermissionBanner() {
    final perms = ref.watch(
      sosAlertControllerProvider.select((s) => s.permissions),
    );
    if (perms.allCriticalGranted) {
      return const SizedBox.shrink();
    }

    String target = 'notifications';
    String missingLabel = 'Notifications permission required for live SOS wake alerts.';
    if (!perms.notificationsGranted) {
      target = 'notifications';
      missingLabel = 'Enable Notifications so live SOS emergency alerts reach you.';
    } else if (!perms.overlayGranted) {
      target = 'overlay';
      missingLabel = 'Allow "Display over other apps" so SOS mini-popups wake your screen.';
    } else if (!perms.fullScreenIntentGranted) {
      target = 'full_screen_intent';
      missingLabel = 'Allow Lock-Screen Alert permission so SOS opens immediately when locked.';
    }

    return Padding(
      padding: const EdgeInsets.only(top: AppTheme.spacingSmall),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFFFFFBEB),
          borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
          border: Border.all(
            color: AppTheme.warningColor.withValues(alpha: 0.45),
          ),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.notifications_active_outlined,
              size: 18,
              color: Color(0xFF92400E),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'SOS Wake-Alert Setup Needed',
                    style: AppTheme.bodyStyle.copyWith(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: const Color(0xFF92400E),
                    ),
                  ),
                  Text(
                    missingLabel,
                    style: AppTheme.captionStyle.copyWith(fontSize: 11.5),
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: () {
                unawaited(
                  ref
                      .read(sosAlertControllerProvider.notifier)
                      .openSettings(target),
                );
              },
              style: TextButton.styleFrom(
                foregroundColor: const Color(0xFF92400E),
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              child: const Text(
                'Fix',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorBanner(
    String message, {
    required bool isOfflineNotice,
    required bool isUrdu,
    required GuardianController notifier,
  }) {
    final accent = isOfflineNotice ? AppTheme.warningColor : AppTheme.errorColor;
    final icon =
        isOfflineNotice ? Icons.cloud_off_rounded : Icons.error_outline_rounded;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
        border: Border.all(
          color: accent.withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        children: [
          Icon(
            icon,
            size: 18,
            color: accent,
          ),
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
            onPressed: notifier.loadOverview,
            child: Text(
              AppStrings.get(isUrdu, 'retry_load'),
              style: const TextStyle(
                color: AppTheme.pakistanGreen,
                fontWeight: FontWeight.w700,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTabSwitcher(GuardianState state, bool isUrdu) {
    final networkCount =
        state.myGuardians.length + state.incomingRequests.length;
    final wardsCount = state.watchedWards.length;

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppTheme.surfaceColor,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusPill),
        border: Border.all(
          color: AppTheme.textSecondary.withValues(alpha: 0.16),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: _buildTabButton(
              index: 0,
              label: AppStrings.get(isUrdu, 'my_safety_network_tab'),
              badgeCount: networkCount > 0 ? networkCount : null,
            ),
          ),
          Expanded(
            child: _buildTabButton(
              index: 1,
              label: AppStrings.get(isUrdu, 'people_i_protect_tab'),
              badgeCount: wardsCount > 0 ? wardsCount : null,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTabButton({
    required int index,
    required String label,
    int? badgeCount,
  }) {
    final isSelected = _selectedTabIndex == index;
    return GestureDetector(
      onTap: () => setState(() => _selectedTabIndex = index),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
        decoration: BoxDecoration(
          color: isSelected ? AppTheme.pakistanGreen : Colors.transparent,
          borderRadius: BorderRadius.circular(AppTheme.cornerRadiusPill),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: isSelected ? Colors.white : AppTheme.textSecondary,
                ),
              ),
            ),
            if (badgeCount != null) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: isSelected
                      ? Colors.white.withValues(alpha: 0.22)
                      : AppTheme.lightGreenSurface,
                  borderRadius: BorderRadius.circular(AppTheme.cornerRadiusPill),
                ),
                child: Text(
                  '$badgeCount',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: isSelected ? Colors.white : AppTheme.pakistanGreen,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildMySafetyNetworkTab(
    GuardianState state,
    bool isUrdu,
    GuardianController notifier,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (state.incomingRequests.isNotEmpty) ...[
          _buildSectionHeader(
            title: AppStrings.get(isUrdu, 'incoming_requests'),
            badgeCount: state.incomingRequests.length,
          ),
          const SizedBox(height: AppTheme.spacingSmall),
          for (final req in state.incomingRequests) ...[
            _buildIncomingRequestCard(req, isUrdu, notifier, state.isSubmitting),
            const SizedBox(height: AppTheme.spacingSmall),
          ],
          const SizedBox(height: AppTheme.spacingMedium),
        ],
        _buildSectionHeader(
          title: AppStrings.get(isUrdu, 'my_rahbar_guardians'),
          action: TextButton.icon(
            onPressed: state.isSubmitting
                ? null
                : () {
                    if (state.myGuardians.length >= _maxConnections) {
                      _showFeedback(
                        AppStrings.get(isUrdu, 'max_guardians_reached'),
                        isError: true,
                      );
                      return;
                    }
                    _showAddGuardianBottomSheet(isUrdu);
                  },
            icon: const Icon(Icons.person_add_alt_1_rounded, size: 17),
            label: Text(
              AppStrings.get(isUrdu, 'add_guardian'),
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
            ),
            style: TextButton.styleFrom(
              foregroundColor: AppTheme.pakistanGreen,
            ),
          ),
        ),
        const SizedBox(height: AppTheme.spacingSmall),
        if (state.myGuardians.isEmpty)
          _buildEmptyCard(
            icon: Icons.shield_outlined,
            message: AppStrings.get(isUrdu, 'no_guardians_empty'),
          )
        else
          for (final guardian in state.myGuardians) ...[
            _buildGuardianLinkCard(guardian, isUrdu, notifier),
            const SizedBox(height: AppTheme.spacingSmall),
          ],
        const SizedBox(height: AppTheme.spacingLarge),
        _buildSectionHeader(
          title: AppStrings.get(isUrdu, 'non_rahbar_contacts_title'),
          subtitle: AppStrings.get(isUrdu, 'non_rahbar_sms_note'),
          action: TextButton.icon(
            onPressed: state.isSubmitting
                ? null
                : () {
                    if (state.emergencyContacts.length >= _maxConnections) {
                      _showFeedback(
                        AppStrings.get(isUrdu, 'max_contacts_reached'),
                        isError: true,
                      );
                      return;
                    }
                    _showAddContactDialog(isUrdu, notifier);
                  },
            icon: const Icon(Icons.sms_outlined, size: 17),
            label: Text(
              AppStrings.get(isUrdu, 'add_contact'),
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
            ),
            style: TextButton.styleFrom(
              foregroundColor: AppTheme.pakistanGreen,
            ),
          ),
        ),
        const SizedBox(height: AppTheme.spacingSmall),
        if (state.emergencyContacts.isEmpty)
          _buildEmptyCard(
            icon: Icons.contact_phone_outlined,
            message: AppStrings.get(isUrdu, 'no_contacts_empty'),
          )
        else
          for (final contact in state.emergencyContacts) ...[
            _buildEmergencyContactCard(contact, isUrdu, notifier),
            const SizedBox(height: AppTheme.spacingSmall),
          ],
      ],
    );
  }

  Widget _buildPeopleIProtectTab(
    GuardianState state,
    Set<String> offlineSmsWardIds,
    bool isUrdu,
  ) {
    if (state.watchedWards.isEmpty) {
      return _buildEmptyCard(
        icon: Icons.visibility_outlined,
        message: AppStrings.get(isUrdu, 'no_wards_empty'),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final ward in state.watchedWards) ...[
          Builder(
            builder: (context) {
              final hasOfflineSms =
                  offlineSmsWardIds.contains(ward.requesterUserId);
              return Container(
                padding: const EdgeInsets.all(AppTheme.spacingMedium),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceColor,
                  borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
                  border: Border.all(
                    color: hasOfflineSms
                        ? AppTheme.primaryColor.withValues(alpha: 0.45)
                        : AppTheme.pakistanGreen.withValues(alpha: 0.18),
                  ),
                  boxShadow: AppTheme.premiumShadow,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        CircleAvatar(
                          radius: 22,
                          backgroundColor: hasOfflineSms
                              ? AppTheme.primaryColor.withValues(alpha: 0.12)
                              : AppTheme.lightGreenSurface,
                          child: Text(
                            ward.counterpartName.isNotEmpty
                                ? ward.counterpartName[0].toUpperCase()
                                : '?',
                            style: TextStyle(
                              color: hasOfflineSms
                                  ? AppTheme.primaryColor
                                  : AppTheme.pakistanGreen,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                ward.counterpartName,
                                style: AppTheme.bodyStyle.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${ward.counterpartAccountNumber} • ${ward.guardianViewLabel}',
                                style: AppTheme.captionStyle.copyWith(
                                  fontSize: 12,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'View Profile',
                          icon: const Icon(
                            Icons.person_outline_rounded,
                            size: 20,
                            color: AppTheme.pakistanGreen,
                          ),
                          onPressed: () =>
                              _showCounterpartProfileDialog(ward, isUrdu),
                        ),
                        IconButton(
                          tooltip: 'Edit Label',
                          icon: const Icon(
                            Icons.edit_outlined,
                            size: 19,
                            color: AppTheme.textSecondary,
                          ),
                          onPressed: () =>
                              _openEditWardLabelFlow(ward, isUrdu),
                        ),
                      ],
                    ),
                    if (hasOfflineSms) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: AppTheme.primaryColor.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(
                            AppTheme.cornerRadiusSm,
                          ),
                          border: Border.all(
                            color: AppTheme.primaryColor.withValues(alpha: 0.3),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.sms_failed_outlined,
                              size: 16,
                              color: AppTheme.primaryColor,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                AppStrings.get(
                                  isUrdu,
                                  'offline_sos_sms_active',
                                ),
                                style: const TextStyle(
                                  color: AppTheme.primaryColor,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    ElevatedButton.icon(
                      onPressed: () {
                        if (widget.onOpenWardLiveMap != null) {
                          widget.onOpenWardLiveMap!(ward);
                        } else {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => GuardianLiveViewerScreen(
                                wardUserId: ward.requesterUserId,
                                wardName: ward.counterpartName,
                                relationship: ward.guardianViewLabel,
                              ),
                            ),
                          );
                        }
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: hasOfflineSms
                            ? AppTheme.primaryColor
                            : AppTheme.pakistanGreen,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            AppTheme.cornerRadiusSm,
                          ),
                        ),
                      ),
                      icon: const Icon(Icons.map_outlined, size: 18),
                      label: Text(
                        AppStrings.get(isUrdu, 'view_live_map'),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: AppTheme.spacingSmall),
        ],
      ],
    );
  }

  Widget _buildSectionHeader({
    required String title,
    String? subtitle,
    int? badgeCount,
    Widget? action,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      title,
                      style: AppTheme.titleStyle.copyWith(fontSize: 16.5),
                    ),
                  ),
                  if (badgeCount != null) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.warningColor.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(
                          AppTheme.cornerRadiusPill,
                        ),
                      ),
                      child: Text(
                        '$badgeCount',
                        style: const TextStyle(
                          color: AppTheme.warningColor,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: AppTheme.captionStyle.copyWith(fontSize: 11.5),
                ),
              ],
            ],
          ),
        ),
        if (action != null) action,
      ],
    );
  }

  Widget _buildIncomingRequestCard(
    GuardianLinkItem req,
    bool isUrdu,
    GuardianController notifier,
    bool isSubmitting,
  ) {
    return Container(
      padding: const EdgeInsets.all(AppTheme.spacingMedium),
      decoration: BoxDecoration(
        color: AppTheme.surfaceColor,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
        border: Border.all(
          color: AppTheme.warningColor.withValues(alpha: 0.35),
        ),
        boxShadow: AppTheme.premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 20,
                backgroundColor: AppTheme.warningColor.withValues(alpha: 0.12),
                child: Text(
                  req.counterpartName.isNotEmpty
                      ? req.counterpartName[0].toUpperCase()
                      : '?',
                  style: const TextStyle(
                    color: AppTheme.warningColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      req.counterpartName,
                      style: AppTheme.bodyStyle.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${req.counterpartAccountNumber} • Requests you as ${req.relationship}',
                      style: AppTheme.captionStyle.copyWith(fontSize: 12),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: () => _showCounterpartProfileDialog(req, isUrdu),
                icon: const Icon(Icons.person_outline_rounded, size: 16),
                label: const Text(
                  'View Profile',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
                style: TextButton.styleFrom(
                  foregroundColor: AppTheme.pakistanGreen,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: isSubmitting
                      ? null
                      : () => _runWithFeedbackDialog(
                            loadingMessage: 'Declining request...',
                            action: () => notifier.respondToRequest(
                              linkId: req.id,
                              action: 'reject',
                            ),
                            successTitle: 'Request Declined',
                            successMessage: 'Guardian request declined.',
                            errorTitle: 'Decline Failed',
                          ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.textSecondary,
                    side: BorderSide(
                      color: AppTheme.textSecondary.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Text(AppStrings.get(isUrdu, 'reject')),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton(
                  onPressed: isSubmitting
                      ? null
                      : () => _openAcceptWithLabelFlow(req, isUrdu, notifier),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.pakistanGreen,
                    foregroundColor: Colors.white,
                  ),
                  child: Text(AppStrings.get(isUrdu, 'accept')),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildGuardianLinkCard(
    GuardianLinkItem guardian,
    bool isUrdu,
    GuardianController notifier,
  ) {
    final badgeColor =
        guardian.isAccepted ? AppTheme.safeColor : AppTheme.warningColor;
    final badgeLabel = AppStrings.get(
      isUrdu,
      guardian.isAccepted ? 'status_accepted' : 'status_pending',
    );

    return Container(
      padding: const EdgeInsets.all(AppTheme.spacingMedium),
      decoration: BoxDecoration(
        color: AppTheme.surfaceColor,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
        border: Border.all(
          color: guardian.isPrimary
              ? AppTheme.pakistanGreen.withValues(alpha: 0.3)
              : AppTheme.textSecondary.withValues(alpha: 0.12),
        ),
        boxShadow: AppTheme.premiumShadow,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          CircleAvatar(
            radius: 21,
            backgroundColor: AppTheme.lightGreenSurface,
            child: Text(
              guardian.counterpartName.isNotEmpty
                  ? guardian.counterpartName[0].toUpperCase()
                  : '?',
              style: const TextStyle(
                color: AppTheme.pakistanGreen,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        guardian.counterpartName,
                        style: AppTheme.bodyStyle.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (guardian.isPrimary) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: AppTheme.lightGreenSurface,
                          borderRadius: BorderRadius.circular(
                            AppTheme.cornerRadiusPill,
                          ),
                        ),
                        child: Text(
                          AppStrings.get(isUrdu, 'primary_badge'),
                          style: const TextStyle(
                            color: AppTheme.pakistanGreen,
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${guardian.counterpartAccountNumber} • ${guardian.relationship} • ${guardian.maskedPhone}',
                  style: AppTheme.captionStyle.copyWith(fontSize: 11.5),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: badgeColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(
                      AppTheme.cornerRadiusPill,
                    ),
                  ),
                  child: Text(
                    badgeLabel,
                    style: TextStyle(
                      color: badgeColor,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: AppStrings.get(isUrdu, 'remove_revoke'),
            icon: const Icon(
              Icons.delete_outline_rounded,
              color: AppTheme.textSecondary,
              size: 20,
            ),
            onPressed: () => _confirmRevokeGuardian(
              guardian,
              isUrdu,
              notifier,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmergencyContactCard(
    NonRahbarEmergencyContact contact,
    bool isUrdu,
    GuardianController notifier,
  ) {
    return Container(
      padding: const EdgeInsets.all(AppTheme.spacingMedium),
      decoration: BoxDecoration(
        color: AppTheme.surfaceColor,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
        border: Border.all(
          color: AppTheme.textSecondary.withValues(alpha: 0.12),
        ),
        boxShadow: AppTheme.premiumShadow,
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppTheme.accentBlue.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
            ),
            child: const Icon(
              Icons.sms_outlined,
              color: AppTheme.accentBlue,
              size: 20,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  contact.name,
                  style: AppTheme.bodyStyle.copyWith(fontWeight: FontWeight.w700),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  '${contact.relationship} • ${contact.phoneNumber}',
                  style: AppTheme.captionStyle.copyWith(fontSize: 12),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: AppStrings.get(isUrdu, 'delete'),
            icon: const Icon(
              Icons.delete_outline_rounded,
              color: AppTheme.textSecondary,
              size: 20,
            ),
            onPressed: () => _confirmDeleteContact(contact, isUrdu, notifier),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyCard({
    required IconData icon,
    required String message,
  }) {
    return Container(
      padding: const EdgeInsets.all(AppTheme.spacingLarge),
      decoration: BoxDecoration(
        color: AppTheme.surfaceColor,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
        border: Border.all(
          color: AppTheme.textSecondary.withValues(alpha: 0.15),
        ),
      ),
      child: Column(
        children: [
          Icon(
            icon,
            size: 36,
            color: AppTheme.textSecondary.withValues(alpha: 0.55),
          ),
          const SizedBox(height: 10),
          Text(
            message,
            style: AppTheme.captionStyle.copyWith(fontSize: 12.5),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Future<void> _confirmRevokeGuardian(
    GuardianLinkItem guardian,
    bool isUrdu,
    GuardianController notifier,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppStrings.get(isUrdu, 'remove_guardian_title')),
        content: Text(AppStrings.get(isUrdu, 'remove_guardian_confirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(AppStrings.get(isUrdu, 'cancel')),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.errorColor,
              foregroundColor: Colors.white,
            ),
            child: Text(AppStrings.get(isUrdu, 'remove_revoke')),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _runWithFeedbackDialog(
        loadingMessage: 'Removing guardian...',
        action: () => notifier.revokeLink(guardian.id),
        successTitle: 'Guardian Removed',
        successMessage: 'Guardian connection removed.',
        errorTitle: 'Remove Failed',
      );
    }
  }

  Future<void> _confirmDeleteContact(
    NonRahbarEmergencyContact contact,
    bool isUrdu,
    GuardianController notifier,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppStrings.get(isUrdu, 'delete_contact_title')),
        content: Text(AppStrings.get(isUrdu, 'delete_contact_confirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(AppStrings.get(isUrdu, 'cancel')),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.errorColor,
              foregroundColor: Colors.white,
            ),
            child: Text(AppStrings.get(isUrdu, 'delete')),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _runWithFeedbackDialog(
        loadingMessage: 'Removing emergency contact...',
        action: () => notifier.deleteEmergencyContact(contact.id),
        successTitle: 'Contact Removed',
        successMessage: 'Emergency contact removed.',
        errorTitle: 'Delete Failed',
      );
    }
  }

  Future<void> _showCounterpartProfileDialog(
    GuardianLinkItem link,
    bool isUrdu,
  ) async {
    final p = link.counterpartProfile;
    final fullName = (p?.fullName?.trim().isNotEmpty == true)
        ? p!.fullName!.trim()
        : link.counterpartName;
    final accountId = (p?.rahbarAccountNumber.trim().isNotEmpty == true)
        ? p!.rahbarAccountNumber.trim()
        : link.counterpartAccountNumber;
    final phone = (p?.phoneNumber?.trim().isNotEmpty == true)
        ? p!.phoneNumber!.trim()
        : link.maskedPhone;
    final locationParts = <String>[
      if (p?.city?.trim().isNotEmpty == true) p!.city!.trim(),
      if (p?.province?.trim().isNotEmpty == true) p!.province!.trim(),
    ];
    final cityText = locationParts.join(', ');
    final bloodGroup = p?.bloodGroup?.trim() ?? '';

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
        ),
        title: Row(
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: AppTheme.lightGreenSurface,
              child: Text(
                fullName.isNotEmpty ? fullName[0].toUpperCase() : '?',
                style: const TextStyle(
                  color: AppTheme.pakistanGreen,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Member Profile',
                style: AppTheme.titleStyle.copyWith(fontSize: 16.5),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _profileDetailRow('Full Name', fullName),
            _profileDetailRow('RAHBAR ID', accountId),
            _profileDetailRow('Phone', phone),
            if (cityText.isNotEmpty) _profileDetailRow('Location', cityText),
            if (bloodGroup.isNotEmpty)
              _profileDetailRow('Blood Group', bloodGroup),
            if (link.isAccepted && link.wardRelationshipLabel != null)
              _profileDetailRow('Saved As', link.guardianViewLabel),
          ],
        ),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.pakistanGreen,
              foregroundColor: Colors.white,
            ),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _profileDetailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Text(
              label,
              style: AppTheme.captionStyle.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: AppTheme.bodyStyle.copyWith(
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openAcceptWithLabelFlow(
    GuardianLinkItem req,
    bool isUrdu,
    GuardianController notifier,
  ) async {
    final chosenLabel = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surfaceColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.cornerRadiusLg),
        ),
      ),
      builder: (_) => _WardLabelSheet(
        link: req,
        title: 'Accept & Save Member As',
        confirmLabel: 'Confirm & Accept',
        initialLabel: req.wardRelationshipLabel,
      ),
    );
    if (chosenLabel == null || !mounted) return;
    await _runWithFeedbackDialog(
      loadingMessage: 'Accepting request...',
      action: () => notifier.respondToRequest(
        linkId: req.id,
        action: 'accept',
        wardRelationshipLabel: chosenLabel,
      ),
      successTitle: 'Request Accepted',
      successMessage: 'Request accepted!',
      errorTitle: 'Accept Failed',
    );
  }

  Future<void> _openEditWardLabelFlow(
    GuardianLinkItem ward,
    bool isUrdu,
  ) async {
    final chosenLabel = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surfaceColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.cornerRadiusLg),
        ),
      ),
      builder: (_) => _WardLabelSheet(
        link: ward,
        title: 'Save Member As',
        confirmLabel: 'Save Label',
        initialLabel: ward.wardRelationshipLabel,
      ),
    );
    if (chosenLabel == null || !mounted) return;
    final notifier = ref.read(guardianControllerProvider.notifier);
    await _runWithFeedbackDialog(
      loadingMessage: 'Updating member label...',
      action: () => notifier.updateWardRelationshipLabel(
        linkId: ward.id,
        wardRelationshipLabel: chosenLabel,
      ),
      successTitle: 'Label Saved',
      successMessage: 'Saved as $chosenLabel.',
      errorTitle: 'Update Failed',
    );
  }

  Future<void> _showAddGuardianBottomSheet(bool isUrdu) async {
    ref.read(guardianControllerProvider.notifier).clearLookupPreview();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surfaceColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.cornerRadiusLg),
        ),
      ),
      builder: (ctx) => _AddGuardianSheet(isUrdu: isUrdu),
    );
  }

  Future<void> _showAddContactDialog(
    bool isUrdu,
    GuardianController notifier,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surfaceColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.cornerRadiusLg),
        ),
      ),
      builder: (ctx) => _AddEmergencyContactSheet(
        isUrdu: isUrdu,
        notifier: notifier,
      ),
    );
  }
}

class _AddEmergencyContactSheet extends ConsumerStatefulWidget {
  final bool isUrdu;
  final GuardianController notifier;

  const _AddEmergencyContactSheet({
    required this.isUrdu,
    required this.notifier,
  });

  @override
  ConsumerState<_AddEmergencyContactSheet> createState() =>
      _AddEmergencyContactSheetState();
}

class _AddEmergencyContactSheetState
    extends ConsumerState<_AddEmergencyContactSheet> {
  late final TextEditingController _nameController;
  late final TextEditingController _phoneController;
  late final TextEditingController _relationController;
  bool _isSaving = false;
  String? _inlineError;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController();
    _phoneController = TextEditingController();
    _relationController = TextEditingController();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _relationController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _nameController.text.trim();
    final phone = _phoneController.text.trim();
    final relation = _relationController.text.trim();
    if (name.isEmpty || phone.isEmpty || relation.isEmpty || _isSaving) return;

    setState(() {
      _isSaving = true;
      _inlineError = null;
    });
    final rootNav = Navigator.of(context, rootNavigator: true);
    unawaited(showActionLoadingDialog(context, 'Saving emergency contact...'));
    bool ok = false;
    try {
      ok = await widget.notifier.addEmergencyContact(
        name: name,
        phoneNumber: phone,
        relationship: relation,
      );
    } finally {
      if (rootNav.mounted && rootNav.canPop()) {
        rootNav.pop();
      }
    }
    if (!mounted) return;
    if (ok) {
      setState(() => _isSaving = false);
      Navigator.of(context).pop();
      if (rootNav.mounted) {
        unawaited(
          showActionResultDialog(
            rootNav.context,
            success: true,
            title: 'Contact Saved',
            message: 'Emergency contact saved!',
          ),
        );
      }
    } else {
      final err = ref.read(guardianControllerProvider).error;
      setState(() {
        _isSaving = false;
        _inlineError = err;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppTheme.spacingLarge,
        AppTheme.spacingLarge,
        AppTheme.spacingLarge,
        AppTheme.spacingLarge + bottomInset,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              AppStrings.get(widget.isUrdu, 'add_contact'),
              style: AppTheme.titleStyle,
            ),
            const SizedBox(height: 6),
            Text(
              AppStrings.get(widget.isUrdu, 'non_rahbar_sms_note'),
              style: AppTheme.captionStyle.copyWith(fontSize: 12),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _nameController,
              decoration: InputDecoration(
                labelText: AppStrings.get(widget.isUrdu, 'contact_name_label'),
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _phoneController,
              keyboardType: TextInputType.phone,
              decoration: InputDecoration(
                labelText: AppStrings.get(widget.isUrdu, 'contact_phone_label'),
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _relationController,
              decoration: InputDecoration(
                labelText: AppStrings.get(widget.isUrdu, 'relationship_label'),
                border: const OutlineInputBorder(),
              ),
            ),
            if (_inlineError != null) ...[
              const SizedBox(height: 8),
              Text(
                _inlineError!,
                style: const TextStyle(
                  color: AppTheme.errorColor,
                  fontSize: 12,
                ),
              ),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    onPressed:
                        _isSaving ? null : () => Navigator.of(context).pop(),
                    child: Text(AppStrings.get(widget.isUrdu, 'cancel')),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.pakistanGreen,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: _isSaving ? null : _submit,
                    child: Text(AppStrings.get(widget.isUrdu, 'save')),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _AddGuardianSheet extends ConsumerStatefulWidget {
  final bool isUrdu;

  const _AddGuardianSheet({required this.isUrdu});

  @override
  ConsumerState<_AddGuardianSheet> createState() => _AddGuardianSheetState();
}

class _AddGuardianSheetState extends ConsumerState<_AddGuardianSheet> {
  String _queryType = 'account_number';
  bool _isPrimary = false;
  late final TextEditingController _queryController;
  late final TextEditingController _relationshipController;
  late final FocusNode _queryFocusNode;

  @override
  void initState() {
    super.initState();
    _queryController = TextEditingController();
    _relationshipController = TextEditingController();
    _queryFocusNode = FocusNode();
  }

  @override
  void dispose() {
    _queryController.dispose();
    _relationshipController.dispose();
    _queryFocusNode.dispose();
    super.dispose();
  }

  TextInputType _keyboardTypeForQuery() {
    switch (_queryType) {
      case 'phone':
        return TextInputType.phone;
      case 'cnic':
        return TextInputType.number;
      case 'account_number':
      default:
        return TextInputType.text;
    }
  }

  String _hintForType() {
    switch (_queryType) {
      case 'phone':
        return AppStrings.get(widget.isUrdu, 'lookup_hint_phone');
      case 'cnic':
        return AppStrings.get(widget.isUrdu, 'lookup_hint_cnic');
      case 'account_number':
      default:
        return AppStrings.get(widget.isUrdu, 'lookup_hint_account');
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(appShellIndexProvider, (prev, next) {
      if (next == 2 && prev != 2 && mounted) {
        unawaited(
          ref.read(guardianControllerProvider.notifier).loadOverview(silent: true),
        );
      }
    });
    final guardianState = ref.watch(guardianControllerProvider);
    final notifier = ref.read(guardianControllerProvider.notifier);
    final preview = guardianState.lookupPreview;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppTheme.spacingLarge,
        AppTheme.spacingLarge,
        AppTheme.spacingLarge,
        AppTheme.spacingLarge + bottomInset,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              AppStrings.get(widget.isUrdu, 'lookup_guardian_title'),
              style: AppTheme.titleStyle,
            ),
            const SizedBox(height: 12),
            if (preview == null) ...[
              Text(
                AppStrings.get(widget.isUrdu, 'lookup_method_label'),
                style: AppTheme.captionStyle.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (final entry in <String, String>{
                    'account_number': 'lookup_account_number',
                    'phone': 'lookup_phone_number',
                    'cnic': 'lookup_cnic',
                  }.entries)
                    ChoiceChip(
                      label: Text(AppStrings.get(widget.isUrdu, entry.value)),
                      selected: _queryType == entry.key,
                      onSelected: (_) {
                        if (_queryType == entry.key) return;
                        _queryFocusNode.unfocus();
                        setState(() => _queryType = entry.key);
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) {
                            _queryFocusNode.requestFocus();
                          }
                        });
                      },
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                key: ValueKey<String>('guardian_lookup_$_queryType'),
                controller: _queryController,
                focusNode: _queryFocusNode,
                keyboardType: _keyboardTypeForQuery(),
                textCapitalization: _queryType == 'account_number'
                    ? TextCapitalization.characters
                    : TextCapitalization.none,
                decoration: InputDecoration(
                  hintText: _hintForType(),
                  border: const OutlineInputBorder(),
                ),
              ),
              if (guardianState.error != null) ...[
                const SizedBox(height: 8),
                Text(
                  guardianState.error!,
                  style: const TextStyle(
                    color: AppTheme.errorColor,
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.pakistanGreen,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: guardianState.isLookingUp
                    ? null
                    : () async {
                        final q = _queryController.text.trim();
                        if (q.isEmpty) return;
                        await notifier.lookupCandidate(
                          queryType: _queryType,
                          queryValue: q,
                        );
                      },
                icon: guardianState.isLookingUp
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.search_rounded, size: 18),
                label: Text(AppStrings.get(widget.isUrdu, 'verify_profile')),
              ),
            ] else ...[
              Container(
                padding: const EdgeInsets.all(AppTheme.spacingMedium),
                decoration: BoxDecoration(
                  color: AppTheme.lightGreenSurface,
                  borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
                  border: Border.all(
                    color: AppTheme.pakistanGreen.withValues(alpha: 0.3),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.verified_rounded,
                          color: AppTheme.pakistanGreen,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            preview.displayName,
                            style: AppTheme.bodyStyle.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${preview.rahbarAccountNumber} • ${preview.maskedPhone}',
                      style: AppTheme.captionStyle.copyWith(fontSize: 12.5),
                    ),
                    if (preview.hasVerifiedProfile) ...[
                      const SizedBox(height: 4),
                      Text(
                        AppStrings.get(widget.isUrdu, 'verified_user_badge'),
                        style: const TextStyle(
                          color: AppTheme.pakistanGreen,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _relationshipController,
                decoration: InputDecoration(
                  labelText: AppStrings.get(
                    widget.isUrdu,
                    'relationship_label',
                  ),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 6),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _isPrimary,
                activeColor: AppTheme.pakistanGreen,
                onChanged: (val) => setState(() => _isPrimary = val ?? false),
                title: Text(
                  AppStrings.get(widget.isUrdu, 'set_as_primary'),
                  style: AppTheme.bodyStyle.copyWith(fontSize: 13.5),
                ),
              ),
              if (guardianState.error != null) ...[
                const SizedBox(height: 4),
                Text(
                  guardianState.error!,
                  style: const TextStyle(
                    color: AppTheme.errorColor,
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: guardianState.isSubmitting
                          ? null
                          : notifier.clearLookupPreview,
                      child: Text(
                        AppStrings.get(widget.isUrdu, 'change_search'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.pakistanGreen,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: guardianState.isSubmitting
                          ? null
                          : () async {
                              final rel = _relationshipController.text.trim();
                              if (rel.isEmpty) return;
                              final rootNav = Navigator.of(
                                this.context,
                                rootNavigator: true,
                              );
                              unawaited(
                                showActionLoadingDialog(
                                  this.context,
                                  'Sending request...',
                                ),
                              );
                              bool sent = false;
                              try {
                                sent = await notifier.sendGuardianRequest(
                                  targetUserId: preview.targetUserId,
                                  relationship: rel,
                                  isPrimary: _isPrimary,
                                );
                              } finally {
                                if (rootNav.mounted && rootNav.canPop()) {
                                  rootNav.pop();
                                }
                              }
                              if (!mounted) return;
                              if (sent) {
                                Navigator.of(this.context).pop();
                                if (rootNav.mounted) {
                                  unawaited(
                                    showActionResultDialog(
                                      rootNav.context,
                                      success: true,
                                      title: 'Request Sent',
                                      message:
                                          'Guardian request sent successfully!',
                                    ),
                                  );
                                }
                              } else {
                                final err =
                                    ref.read(guardianControllerProvider).error;
                                await showActionResultDialog(
                                  this.context,
                                  success: false,
                                  title: 'Request Failed',
                                  message: err ??
                                      'Unable to send guardian request.',
                                );
                              }
                            },
                      child:
                          Text(AppStrings.get(widget.isUrdu, 'send_request')),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _WardLabelSheet extends StatefulWidget {
  final GuardianLinkItem link;
  final String title;
  final String confirmLabel;
  final String? initialLabel;

  const _WardLabelSheet({
    required this.link,
    required this.title,
    required this.confirmLabel,
    this.initialLabel,
  });

  @override
  State<_WardLabelSheet> createState() => _WardLabelSheetState();
}

class _WardLabelSheetState extends State<_WardLabelSheet> {
  static const List<String> _presets = <String>[
    'Son',
    'Daughter',
    'Brother',
    'Sister',
    'Spouse',
    'Parent',
    'Friend',
    'Other',
  ];

  late String _selectedPreset;
  late final TextEditingController _customController;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialLabel?.trim() ?? '';
    if (initial.isNotEmpty && _presets.contains(initial) && initial != 'Other') {
      _selectedPreset = initial;
      _customController = TextEditingController();
    } else if (initial.isNotEmpty) {
      _selectedPreset = 'Other';
      _customController = TextEditingController(text: initial);
    } else {
      _selectedPreset = 'Son';
      _customController = TextEditingController();
    }
  }

  @override
  void dispose() {
    _customController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.link.counterpartProfile;
    final displayName = (p?.fullName?.trim().isNotEmpty == true)
        ? p!.fullName!.trim()
        : widget.link.counterpartName;
    final accountId = (p?.rahbarAccountNumber.trim().isNotEmpty == true)
        ? p!.rahbarAccountNumber.trim()
        : widget.link.counterpartAccountNumber;
    final phone = (p?.phoneNumber?.trim().isNotEmpty == true)
        ? p!.phoneNumber!.trim()
        : widget.link.maskedPhone;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppTheme.spacingLarge,
        AppTheme.spacingLarge,
        AppTheme.spacingLarge,
        AppTheme.spacingLarge + bottomInset,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.title, style: AppTheme.titleStyle),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.lightGreenSurface,
                borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
                border: Border.all(
                  color: AppTheme.pakistanGreen.withValues(alpha: 0.25),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    displayName,
                    style: AppTheme.bodyStyle.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '$accountId • $phone',
                    style: AppTheme.captionStyle.copyWith(fontSize: 12),
                  ),
                  if (p?.city?.trim().isNotEmpty == true ||
                      p?.bloodGroup?.trim().isNotEmpty == true) ...[
                    const SizedBox(height: 2),
                    Text(
                      <String>[
                        if (p?.city?.trim().isNotEmpty == true) p!.city!.trim(),
                        if (p?.bloodGroup?.trim().isNotEmpty == true)
                          'Blood: ${p!.bloodGroup!.trim()}',
                      ].join(' • '),
                      style: AppTheme.captionStyle.copyWith(fontSize: 11.5),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Save as',
              style: AppTheme.captionStyle.copyWith(
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final preset in _presets)
                  ChoiceChip(
                    label: Text(preset),
                    selected: _selectedPreset == preset,
                    onSelected: (_) =>
                        setState(() => _selectedPreset = preset),
                  ),
              ],
            ),
            if (_selectedPreset == 'Other') ...[
              const SizedBox(height: 12),
              TextField(
                controller: _customController,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                  labelText: 'Custom relationship label',
                  hintText: 'e.g., Nephew, Aunt, Colleague',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Cancel'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.pakistanGreen,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () {
                      final label = _selectedPreset == 'Other'
                          ? _customController.text.trim()
                          : _selectedPreset;
                      if (label.isEmpty) return;
                      Navigator.of(context).pop(label);
                    },
                    child: Text(widget.confirmLabel),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
