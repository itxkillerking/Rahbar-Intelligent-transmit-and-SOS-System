import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/auth/auth_controller.dart';
import '../../application/guardian_controller.dart';
import '../../application/guardian_offline_sms_controller.dart';
import '../../application/locale_controller.dart';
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

class _GuardianScreenState extends ConsumerState<GuardianScreen> {
  static const int _maxConnections = 5;
  int _selectedTabIndex = 0;
  bool? _hasSmsPermissions;
  bool _isRequestingSmsPerms = false;

  @override
  void initState() {
    super.initState();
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
                                '${ward.counterpartAccountNumber} • ${ward.relationship}',
                                style: AppTheme.captionStyle.copyWith(
                                  fontSize: 12,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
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
                                relationship: ward.relationship,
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
                      '${req.counterpartAccountNumber} • ${req.relationship}',
                      style: AppTheme.captionStyle.copyWith(fontSize: 12),
                    ),
                  ],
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
                      : () => notifier.respondToRequest(
                            linkId: req.id,
                            action: 'reject',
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
                      : () => notifier.respondToRequest(
                            linkId: req.id,
                            action: 'accept',
                          ),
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
      await notifier.revokeLink(guardian.id);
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
      await notifier.deleteEmergencyContact(contact.id);
    }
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
    final ok = await widget.notifier.addEmergencyContact(
      name: name,
      phoneNumber: phone,
      relationship: relation,
    );
    if (!mounted) return;
    if (ok) {
      setState(() => _isSaving = false);
      Navigator.of(context).pop();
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

  @override
  void initState() {
    super.initState();
    _queryController = TextEditingController();
    _relationshipController = TextEditingController();
  }

  @override
  void dispose() {
    _queryController.dispose();
    _relationshipController.dispose();
    super.dispose();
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
                        setState(() => _queryType = entry.key);
                      },
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _queryController,
                keyboardType: _queryType == 'phone' || _queryType == 'cnic'
                    ? TextInputType.phone
                    : TextInputType.text,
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
                              final sent = await notifier.sendGuardianRequest(
                                targetUserId: preview.targetUserId,
                                relationship: rel,
                                isPrimary: _isPrimary,
                              );
                              if (!mounted) return;
                              if (sent) {
                                Navigator.of(this.context).pop();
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
