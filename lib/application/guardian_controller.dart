import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/guardian.dart';
import '../domain/repositories/guardian_repository.dart';
import 'auth/auth_controller.dart';
import 'providers.dart';

class GuardianState {
  final GuardianNetworkOverview? overview;
  final GuardianLookupPreview? lookupPreview;
  final WardLiveSummary? selectedWardSummary;
  final bool isLoading;
  final bool isLookingUp;
  final bool isSubmitting;
  final bool isLoadingWardSummary;
  final String? error;

  const GuardianState({
    this.overview,
    this.lookupPreview,
    this.selectedWardSummary,
    this.isLoading = false,
    this.isLookingUp = false,
    this.isSubmitting = false,
    this.isLoadingWardSummary = false,
    this.error,
  });

  String get myAccountNumber => overview?.myAccountNumber ?? '';

  bool get liveShareEnabled => overview?.liveShareEnabled ?? true;

  List<GuardianLinkItem> get myGuardians =>
      overview?.myGuardians ?? const <GuardianLinkItem>[];

  List<GuardianLinkItem> get incomingRequests =>
      overview?.incomingRequests ?? const <GuardianLinkItem>[];

  List<GuardianLinkItem> get watchedWards =>
      overview?.watchedWards ?? const <GuardianLinkItem>[];

  List<NonRahbarEmergencyContact> get emergencyContacts =>
      overview?.emergencyContacts ?? const <NonRahbarEmergencyContact>[];

  /// Legacy view adapter preserving compatibility for unmigrated UI widgets.
  List<Guardian> get guardians => myGuardians
      .map((item) => item.toLegacyGuardian())
      .toList(growable: false);

  GuardianState copyWith({
    GuardianNetworkOverview? overview,
    GuardianLookupPreview? lookupPreview,
    bool clearLookupPreview = false,
    WardLiveSummary? selectedWardSummary,
    bool clearSelectedWardSummary = false,
    bool? isLoading,
    bool? isLookingUp,
    bool? isSubmitting,
    bool? isLoadingWardSummary,
    String? error,
    bool clearError = false,
  }) {
    return GuardianState(
      overview: overview ?? this.overview,
      lookupPreview:
          clearLookupPreview ? null : (lookupPreview ?? this.lookupPreview),
      selectedWardSummary: clearSelectedWardSummary
          ? null
          : (selectedWardSummary ?? this.selectedWardSummary),
      isLoading: isLoading ?? this.isLoading,
      isLookingUp: isLookingUp ?? this.isLookingUp,
      isSubmitting: isSubmitting ?? this.isSubmitting,
      isLoadingWardSummary:
          isLoadingWardSummary ?? this.isLoadingWardSummary,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class GuardianController extends StateNotifier<GuardianState> {
  final Ref _ref;

  GuardianController(this._ref, {bool autoLoad = true})
      : super(GuardianState(isLoading: autoLoad)) {
    if (autoLoad) {
      loadOverview();
    }
  }

  GuardianRepository get _repo => _ref.read(guardianRepositoryProvider);

  String _profileAccountFallback() {
    if (!_ref.exists(authControllerProvider)) return '';
    try {
      return _ref.read(authControllerProvider).profile?.rahbarAccountNumber?.trim() ??
          '';
    } catch (_) {
      return '';
    }
  }

  Future<void> _syncOverviewAndCache(
    GuardianNetworkOverview overview, {
    bool clearLookup = false,
  }) async {
    final effectiveOverview = overview.myAccountNumber.trim().isEmpty
        ? overview.copyWith(myAccountNumber: _profileAccountFallback())
        : overview;
    state = state.copyWith(
      overview: effectiveOverview,
      isLoading: false,
      isSubmitting: false,
      clearLookupPreview: clearLookup,
      clearError: true,
    );
    try {
      await _ref
          .read(offlineSmsRecipientCacheProvider)
          .saveFromOverview(effectiveOverview);
    } catch (_) {}
  }

  Future<void> loadOverview() async {
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final overview = await _repo.fetchOverview();
      if (!mounted) return;
      await _syncOverviewAndCache(overview);
    } catch (e) {
      if (!mounted) return;
      state = state.copyWith(isLoading: false, error: e.toString());
    }
  }

  Future<GuardianLookupPreview?> lookupCandidate({
    required String queryType,
    required String queryValue,
  }) async {
    state = state.copyWith(
      isLookingUp: true,
      clearLookupPreview: true,
      clearError: true,
    );
    try {
      final preview = await _repo.lookupUser(
        queryType: queryType,
        queryValue: queryValue,
      );
      if (!mounted) return preview;
      state = state.copyWith(
        lookupPreview: preview,
        isLookingUp: false,
        clearError: true,
      );
      return preview;
    } catch (e) {
      if (!mounted) return null;
      state = state.copyWith(
        isLookingUp: false,
        clearLookupPreview: true,
        error: e.toString(),
      );
      return null;
    }
  }

  void clearLookupPreview() {
    state = state.copyWith(clearLookupPreview: true, clearError: true);
  }

  Future<bool> sendGuardianRequest({
    required String targetUserId,
    required String relationship,
    bool isPrimary = false,
  }) async {
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      await _repo.sendGuardianRequest(
        targetUserId: targetUserId,
        relationship: relationship,
        isPrimary: isPrimary,
      );
      final overview = await _repo.fetchOverview();
      if (!mounted) return true;
      await _syncOverviewAndCache(overview, clearLookup: true);
      return true;
    } catch (e) {
      if (!mounted) return false;
      state = state.copyWith(isSubmitting: false, error: e.toString());
      return false;
    }
  }

  Future<bool> respondToRequest({
    required String linkId,
    required String action,
  }) async {
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      await _repo.respondToRequest(linkId: linkId, action: action);
      final overview = await _repo.fetchOverview();
      if (!mounted) return true;
      await _syncOverviewAndCache(overview);
      return true;
    } catch (e) {
      if (!mounted) return false;
      state = state.copyWith(isSubmitting: false, error: e.toString());
      return false;
    }
  }

  Future<bool> revokeLink(String linkId) async {
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      await _repo.revokeLink(linkId);
      final overview = await _repo.fetchOverview();
      if (!mounted) return true;
      await _syncOverviewAndCache(overview);
      return true;
    } catch (e) {
      if (!mounted) return false;
      state = state.copyWith(isSubmitting: false, error: e.toString());
      return false;
    }
  }

  Future<bool> addEmergencyContact({
    required String name,
    required String phoneNumber,
    required String relationship,
  }) async {
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      await _repo.addEmergencyContact(
        name: name,
        phoneNumber: phoneNumber,
        relationship: relationship,
      );
      final overview = await _repo.fetchOverview();
      if (!mounted) return true;
      await _syncOverviewAndCache(overview);
      return true;
    } catch (e) {
      if (!mounted) return false;
      state = state.copyWith(isSubmitting: false, error: e.toString());
      return false;
    }
  }

  Future<bool> deleteEmergencyContact(String contactId) async {
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      await _repo.deleteEmergencyContact(contactId);
      final overview = await _repo.fetchOverview();
      if (!mounted) return true;
      await _syncOverviewAndCache(overview);
      return true;
    } catch (e) {
      if (!mounted) return false;
      state = state.copyWith(isSubmitting: false, error: e.toString());
      return false;
    }
  }

  /// Optimistically toggles [liveShareEnabled] and rolls back cleanly if the
  /// backend request fails.
  Future<bool> toggleLiveShare(bool enabled) async {
    final previousOverview = state.overview;
    final previousEnabled = state.liveShareEnabled;
    if (previousOverview != null) {
      state = state.copyWith(
        overview: previousOverview.copyWith(liveShareEnabled: enabled),
        clearError: true,
      );
    }

    try {
      final confirmed = await _repo.updateLiveShare(enabled);
      if (!mounted) return true;
      final currentOverview = state.overview;
      if (currentOverview != null) {
        state = state.copyWith(
          overview: currentOverview.copyWith(liveShareEnabled: confirmed),
          clearError: true,
        );
      }
      return true;
    } catch (e) {
      if (!mounted) return false;
      final rollbackOverview = state.overview;
      state = state.copyWith(
        overview: rollbackOverview?.copyWith(liveShareEnabled: previousEnabled),
        error: e.toString(),
      );
      return false;
    }
  }

  Future<WardLiveSummary?> loadWardLiveSummary(
    String wardId, {
    bool silent = false,
  }) async {
    if (!silent) {
      state = state.copyWith(isLoadingWardSummary: true, clearError: true);
    }
    try {
      final summary = await _repo.fetchWardLiveSummary(wardId);
      if (!mounted) return summary;
      state = state.copyWith(
        selectedWardSummary: summary,
        isLoadingWardSummary: false,
        clearError: true,
      );
      return summary;
    } catch (e) {
      if (!mounted) return null;
      state = state.copyWith(
        isLoadingWardSummary: false,
        error: e.toString(),
      );
      return null;
    }
  }
}

final guardianControllerProvider =
    StateNotifierProvider<GuardianController, GuardianState>((ref) {
  return GuardianController(ref);
});
