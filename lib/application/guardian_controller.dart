import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../core/network/api_client.dart';
import '../data/repositories/http_guardian_repository.dart';
import '../data/services/guardian_local_cache.dart';
import '../domain/models/guardian.dart';
import '../domain/repositories/guardian_repository.dart';
import 'auth/auth_controller.dart';
import 'providers.dart';

const String _offlineCachedNetworkMessage =
    'Offline — showing cached safety network & SMS contacts.';

class GuardianState {
  final GuardianNetworkOverview? overview;
  final GuardianLookupPreview? lookupPreview;
  final WardLiveSummary? selectedWardSummary;
  final bool isLoading;
  final bool isLookingUp;
  final bool isSubmitting;
  final bool isLoadingWardSummary;
  final bool isOfflineNotice;
  final String? error;

  const GuardianState({
    this.overview,
    this.lookupPreview,
    this.selectedWardSummary,
    this.isLoading = false,
    this.isLookingUp = false,
    this.isSubmitting = false,
    this.isLoadingWardSummary = false,
    this.isOfflineNotice = false,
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
    bool? isOfflineNotice,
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
      isOfflineNotice: clearError
          ? false
          : (isOfflineNotice ?? this.isOfflineNotice),
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class GuardianController extends StateNotifier<GuardianState> {
  final Ref _ref;
  ProviderSubscription<AuthState>? _authStatusSub;
  ProviderSubscription<String>? _profileAcctSub;
  String? _activeScope;

  GuardianController(this._ref, {bool autoLoad = true})
      : super(GuardianState(isLoading: autoLoad)) {
    _attachAuthListeners();
    if (autoLoad) {
      loadOverview();
    }
  }

  GuardianRepository get _repo => _ref.read(guardianRepositoryProvider);

  GuardianLocalCache get _localCache => _ref.read(guardianLocalCacheProvider);

  void _attachAuthListeners() {
    if (!_ref.exists(authControllerProvider)) return;
    try {
      _authStatusSub = _ref.listen<AuthState>(
        authControllerProvider.select((s) => s.status),
        (prev, next) {
          if (prev != AuthState.unauthenticated &&
              next == AuthState.unauthenticated) {
            unawaited(_clearOnLogout());
          } else if (prev != AuthState.authenticated &&
              next == AuthState.authenticated) {
            unawaited(loadOverview());
          }
        },
      );
      _profileAcctSub = _ref.listen<String>(
        authControllerProvider.select(
          (s) => s.profile?.rahbarAccountNumber ?? '',
        ),
        (_, nextAcct) {
          final trimmed = nextAcct.trim();
          if (trimmed.isEmpty || !mounted) return;
          final current = state.overview;
          if (current != null && current.myAccountNumber.trim().isEmpty) {
            final updated = current.copyWith(myAccountNumber: trimmed);
            state = state.copyWith(overview: updated);
            unawaited(_saveSnapshot(updated));
          }
        },
      );
    } catch (_) {}
  }

  @override
  void dispose() {
    _authStatusSub?.close();
    _profileAcctSub?.close();
    super.dispose();
  }

  Future<void> _clearOnLogout() async {
    final prevScope = _activeScope;
    _activeScope = null;
    try {
      if (prevScope != null) {
        await _localCache.clearScope(scope: prevScope);
      }
      await _localCache.clearAll();
    } catch (_) {}
    if (!mounted) return;
    state = const GuardianState(isLoading: false);
  }

  String _profileAccountFallback() {
    if (!_ref.exists(authControllerProvider)) return '';
    try {
      return _ref
              .read(authControllerProvider)
              .profile
              ?.rahbarAccountNumber
              ?.trim() ??
          '';
    } catch (_) {
      return '';
    }
  }

  void _triggerProfileLoadIfMissing() {
    if (!_ref.exists(authControllerProvider)) return;
    try {
      final authState = _ref.read(authControllerProvider);
      final hasAcct =
          (authState.profile?.rahbarAccountNumber ?? '').trim().isNotEmpty;
      if (!hasAcct && authState.status == AuthState.authenticated) {
        unawaited(_ref.read(authControllerProvider.notifier).loadProfile());
      }
    } catch (_) {}
  }

  bool _isNetworkError(Object error) {
    if (error is SocketException ||
        error is TimeoutException ||
        error is http.ClientException) {
      return true;
    }
    if (error is GuardianApiException || error is ApiException) {
      return false;
    }
    final lower = error.toString().toLowerCase();
    return lower.contains('socketexception') ||
        lower.contains('clientexception') ||
        lower.contains('failed host lookup') ||
        lower.contains('connection refused') ||
        lower.contains('connection reset') ||
        lower.contains('network is unreachable') ||
        lower.contains('timed out');
  }

  String _formatError(Object error) {
    if (_isNetworkError(error)) {
      return _offlineCachedNetworkMessage;
    }
    if (error is GuardianApiException) {
      return error.message;
    }
    if (error is ApiException) {
      try {
        final decoded = jsonDecode(error.message);
        if (decoded is Map<String, dynamic>) {
          final detail = decoded['detail'];
          if (detail is String && detail.trim().isNotEmpty) {
            return detail.trim();
          }
          if (detail is List && detail.isNotEmpty) {
            final msgs = detail
                .whereType<Map<String, dynamic>>()
                .map((m) => m['msg']?.toString() ?? '')
                .map((m) => m.replaceFirst(RegExp(r'^Value error,\s*'), '').trim())
                .where((m) => m.isNotEmpty)
                .toList(growable: false);
            if (msgs.isNotEmpty) {
              return msgs.join('; ');
            }
          }
        }
      } catch (_) {}
      return 'Request failed (${error.statusCode}). Please try again.';
    }
    return error.toString();
  }

  GuardianNetworkOverview _applyAccountFallback(
    GuardianNetworkOverview overview,
  ) {
    if (overview.myAccountNumber.trim().isNotEmpty) return overview;
    final fallback = _profileAccountFallback();
    return fallback.isNotEmpty
        ? overview.copyWith(myAccountNumber: fallback)
        : overview;
  }

  Future<void> _saveSnapshot(
    GuardianNetworkOverview overview, {
    List<PendingEmergencyContactCreate>? pendingCreates,
    List<String>? pendingDeletes,
    String? scope,
  }) async {
    final resolvedScope = scope ?? _activeScope ?? await _localCache.resolveScope();
    _activeScope = resolvedScope;
    final existing = await _localCache.load(scope: resolvedScope);
    final effective = _applyAccountFallback(overview);
    await _localCache.save(
      GuardianCachedSnapshot(
        overview: effective,
        pendingCreates: pendingCreates ??
            existing?.pendingCreates ??
            const <PendingEmergencyContactCreate>[],
        pendingDeletes:
            pendingDeletes ?? existing?.pendingDeletes ?? const <String>[],
      ),
      scope: resolvedScope,
    );
    try {
      await _ref
          .read(offlineSmsRecipientCacheProvider)
          .saveFromOverview(effective);
    } catch (_) {}
  }

  Future<void> _syncOverviewAndCache(
    GuardianNetworkOverview overview, {
    bool clearLookup = false,
    List<PendingEmergencyContactCreate> pendingCreates =
        const <PendingEmergencyContactCreate>[],
    List<String> pendingDeletes = const <String>[],
    String? scope,
  }) async {
    final effectiveOverview = _applyAccountFallback(overview);
    state = state.copyWith(
      overview: effectiveOverview,
      isLoading: false,
      isSubmitting: false,
      clearLookupPreview: clearLookup,
      clearError: true,
    );
    await _saveSnapshot(
      effectiveOverview,
      pendingCreates: pendingCreates,
      pendingDeletes: pendingDeletes,
      scope: scope,
    );
  }

  Future<GuardianCachedSnapshot?> _flushPendingMutations(
    GuardianCachedSnapshot? cached,
    String scope,
  ) async {
    if (cached == null) return null;
    if (cached.pendingCreates.isEmpty && cached.pendingDeletes.isEmpty) {
      return cached;
    }

    final remainingDeletes = <String>[];
    for (var i = 0; i < cached.pendingDeletes.length; i++) {
      final contactId = cached.pendingDeletes[i];
      if (contactId.startsWith('local-')) continue;
      try {
        await _repo.deleteEmergencyContact(contactId);
      } catch (e) {
        if (e is GuardianApiException && e.statusCode == 404) {
          continue;
        }
        if (_isNetworkError(e)) {
          remainingDeletes.addAll(cached.pendingDeletes.sublist(i));
          final updatedSnapshot = GuardianCachedSnapshot(
            overview: cached.overview,
            pendingCreates: cached.pendingCreates,
            pendingDeletes: remainingDeletes,
          );
          await _localCache.save(updatedSnapshot, scope: scope);
          rethrow;
        }
      }
    }

    final remainingCreates = <PendingEmergencyContactCreate>[];
    for (var i = 0; i < cached.pendingCreates.length; i++) {
      final item = cached.pendingCreates[i];
      try {
        await _repo.addEmergencyContact(
          name: item.name,
          phoneNumber: item.phoneNumber,
          relationship: item.relationship,
        );
      } catch (e) {
        if (_isNetworkError(e)) {
          remainingCreates.addAll(cached.pendingCreates.sublist(i));
          final updatedSnapshot = GuardianCachedSnapshot(
            overview: cached.overview,
            pendingCreates: remainingCreates,
            pendingDeletes: remainingDeletes,
          );
          await _localCache.save(updatedSnapshot, scope: scope);
          rethrow;
        }
      }
    }

    final flushed = GuardianCachedSnapshot(
      overview: cached.overview,
      pendingCreates: remainingCreates,
      pendingDeletes: remainingDeletes,
    );
    await _localCache.save(flushed, scope: scope);
    return flushed;
  }

  Future<void> loadOverview({bool silent = false}) async {
    _triggerProfileLoadIfMissing();
    final scope = await _localCache.resolveScope();
    final scopeChanged = _activeScope != null && _activeScope != scope;
    _activeScope = scope;

    final cached = await _localCache.load(scope: scope);
    if (!mounted) return;
    if (scopeChanged) {
      state = GuardianState(
        overview: cached?.overview != null
            ? _applyAccountFallback(cached!.overview!)
            : null,
        isLoading: !silent,
      );
    } else if (state.overview == null && cached?.overview != null) {
      state = state.copyWith(
        overview: _applyAccountFallback(cached!.overview!),
        isLoading: !silent,
        clearError: !silent,
      );
    } else if (!silent) {
      state = state.copyWith(isLoading: true, clearError: true);
    }

    try {
      await _flushPendingMutations(cached, scope);
      final overview = await _repo.fetchOverview();
      if (!mounted) return;
      await _syncOverviewAndCache(overview, scope: scope);
    } catch (e) {
      if (!mounted) return;
      final networkFailure = _isNetworkError(e);
      GuardianNetworkOverview? fallbackOverview =
          state.overview ?? cached?.overview;
      final profileAcct = _profileAccountFallback();
      if (fallbackOverview == null && profileAcct.isNotEmpty) {
        fallbackOverview = GuardianNetworkOverview(
          myAccountNumber: profileAcct,
          liveShareEnabled: true,
        );
      } else if (fallbackOverview != null) {
        fallbackOverview = _applyAccountFallback(fallbackOverview);
      }

      if (fallbackOverview != null) {
        try {
          await _ref
              .read(offlineSmsRecipientCacheProvider)
              .saveFromOverview(fallbackOverview);
        } catch (_) {}
      }

      state = state.copyWith(
        overview: fallbackOverview,
        isLoading: false,
        isOfflineNotice: networkFailure,
        error: _formatError(e),
      );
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
        isOfflineNotice: _isNetworkError(e),
        error: _formatError(e),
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
      state = state.copyWith(
        isSubmitting: false,
        isOfflineNotice: _isNetworkError(e),
        error: _formatError(e),
      );
      return false;
    }
  }

  Future<bool> respondToRequest({
    required String linkId,
    required String action,
    String? wardRelationshipLabel,
  }) async {
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      final updatedLink = await _repo.respondToRequest(
        linkId: linkId,
        action: action,
        wardRelationshipLabel: wardRelationshipLabel,
      );
      if (!mounted) return true;

      final current = state.overview;
      if (current != null) {
        final nextIncoming = current.incomingRequests
            .where((r) => r.id != linkId)
            .toList(growable: false);
        final nextWards = action == 'accept'
            ? <GuardianLinkItem>[
                ...current.watchedWards.where((w) => w.id != linkId),
                updatedLink,
              ]
            : current.watchedWards;
        final immediateOverview = current.copyWith(
          incomingRequests: nextIncoming,
          watchedWards: nextWards,
        );
        await _syncOverviewAndCache(immediateOverview);
      }

      try {
        final overview = await _repo.fetchOverview();
        if (!mounted) return true;
        await _syncOverviewAndCache(overview);
      } catch (refreshErr) {
        if (!_isNetworkError(refreshErr)) rethrow;
      }
      return true;
    } catch (e) {
      if (!mounted) return false;
      state = state.copyWith(
        isSubmitting: false,
        isOfflineNotice: _isNetworkError(e),
        error: _formatError(e),
      );
      return false;
    }
  }

  Future<bool> updateWardRelationshipLabel({
    required String linkId,
    required String wardRelationshipLabel,
  }) async {
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      final updatedLink = await _repo.updateWardRelationshipLabel(
        linkId: linkId,
        wardRelationshipLabel: wardRelationshipLabel,
      );
      if (!mounted) return true;
      final current = state.overview;
      if (current != null) {
        final nextWards = current.watchedWards
            .map((w) => w.id == linkId ? updatedLink : w)
            .toList(growable: false);
        await _syncOverviewAndCache(current.copyWith(watchedWards: nextWards));
      } else {
        state = state.copyWith(isSubmitting: false, clearError: true);
      }
      return true;
    } catch (e) {
      if (!mounted) return false;
      state = state.copyWith(
        isSubmitting: false,
        isOfflineNotice: _isNetworkError(e),
        error: _formatError(e),
      );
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
      state = state.copyWith(
        isSubmitting: false,
        isOfflineNotice: _isNetworkError(e),
        error: _formatError(e),
      );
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
      final created = await _repo.addEmergencyContact(
        name: name,
        phoneNumber: phoneNumber,
        relationship: relationship,
      );
      try {
        final overview = await _repo.fetchOverview();
        if (!mounted) return true;
        await _syncOverviewAndCache(overview);
      } catch (refreshErr) {
        if (!_isNetworkError(refreshErr)) rethrow;
        if (!mounted) return true;
        final current = state.overview ??
            GuardianNetworkOverview(
              myAccountNumber: _profileAccountFallback(),
              liveShareEnabled: state.liveShareEnabled,
            );
        final updated = current.copyWith(
          emergencyContacts: <NonRahbarEmergencyContact>[
            ...current.emergencyContacts,
            created,
          ],
        );
        await _syncOverviewAndCache(updated);
      }
      return true;
    } catch (e) {
      if (!mounted) return false;
      if (_isNetworkError(e)) {
        final scope = _activeScope ?? await _localCache.resolveScope();
        final cached = await _localCache.load(scope: scope);
        final current = state.overview ??
            cached?.overview ??
            GuardianNetworkOverview(
              myAccountNumber: _profileAccountFallback(),
              liveShareEnabled: state.liveShareEnabled,
            );
        if (current.emergencyContacts.length >= 5) {
          state = state.copyWith(
            isSubmitting: false,
            isOfflineNotice: false,
            error: 'Maximum of 5 emergency contacts allowed.',
          );
          return false;
        }
        final pending = PendingEmergencyContactCreate(
          tempId: 'local-${DateTime.now().microsecondsSinceEpoch}',
          name: name.trim(),
          phoneNumber: phoneNumber.trim(),
          relationship: relationship.trim(),
          createdAt: DateTime.now().toUtc(),
        );
        final updatedOverview = _applyAccountFallback(
          current.copyWith(
            emergencyContacts: <NonRahbarEmergencyContact>[
              ...current.emergencyContacts,
              pending.toContact(),
            ],
          ),
        );
        final updatedCreates = <PendingEmergencyContactCreate>[
          ...(cached?.pendingCreates ?? const <PendingEmergencyContactCreate>[]),
          pending,
        ];
        await _saveSnapshot(
          updatedOverview,
          pendingCreates: updatedCreates,
          pendingDeletes: cached?.pendingDeletes,
          scope: scope,
        );
        if (!mounted) return true;
        state = state.copyWith(
          overview: updatedOverview,
          isSubmitting: false,
          isOfflineNotice: true,
          error: _offlineCachedNetworkMessage,
        );
        return true;
      }

      state = state.copyWith(
        isSubmitting: false,
        isOfflineNotice: false,
        error: _formatError(e),
      );
      return false;
    }
  }

  Future<bool> deleteEmergencyContact(String contactId) async {
    state = state.copyWith(isSubmitting: true, clearError: true);

    final scope = _activeScope ?? await _localCache.resolveScope();
    final cached = await _localCache.load(scope: scope);

    // Unsynced local-only contacts are removed directly without calling DELETE.
    if (contactId.startsWith('local-')) {
      final current = state.overview ?? cached?.overview;
      if (current != null) {
        final updatedOverview = _applyAccountFallback(
          current.copyWith(
            emergencyContacts: current.emergencyContacts
                .where((c) => c.id != contactId)
                .toList(growable: false),
          ),
        );
        final updatedCreates = (cached?.pendingCreates ??
                const <PendingEmergencyContactCreate>[])
            .where((c) => c.tempId != contactId)
            .toList(growable: false);
        await _saveSnapshot(
          updatedOverview,
          pendingCreates: updatedCreates,
          pendingDeletes: cached?.pendingDeletes,
          scope: scope,
        );
        if (!mounted) return true;
        state = state.copyWith(
          overview: updatedOverview,
          isSubmitting: false,
          clearError: true,
        );
      } else {
        state = state.copyWith(isSubmitting: false, clearError: true);
      }
      return true;
    }

    try {
      await _repo.deleteEmergencyContact(contactId);
      final overview = await _repo.fetchOverview();
      if (!mounted) return true;
      await _syncOverviewAndCache(overview, scope: scope);
      return true;
    } catch (e) {
      if (!mounted) return false;
      if (e is GuardianApiException && e.statusCode == 404) {
        final current = state.overview ?? cached?.overview;
        if (current != null) {
          final updatedOverview = current.copyWith(
            emergencyContacts: current.emergencyContacts
                .where((c) => c.id != contactId)
                .toList(growable: false),
          );
          await _syncOverviewAndCache(updatedOverview, scope: scope);
          return true;
        }
      }

      if (_isNetworkError(e)) {
        final current = state.overview ?? cached?.overview;
        if (current != null) {
          final updatedOverview = _applyAccountFallback(
            current.copyWith(
              emergencyContacts: current.emergencyContacts
                  .where((c) => c.id != contactId)
                  .toList(growable: false),
            ),
          );
          final existingDeletes =
              cached?.pendingDeletes ?? const <String>[];
          final updatedDeletes = existingDeletes.contains(contactId)
              ? existingDeletes
              : <String>[...existingDeletes, contactId];
          await _saveSnapshot(
            updatedOverview,
            pendingCreates: cached?.pendingCreates,
            pendingDeletes: updatedDeletes,
            scope: scope,
          );
          if (!mounted) return true;
          state = state.copyWith(
            overview: updatedOverview,
            isSubmitting: false,
            isOfflineNotice: true,
            error: _offlineCachedNetworkMessage,
          );
          return true;
        }
      }

      state = state.copyWith(
        isSubmitting: false,
        isOfflineNotice: _isNetworkError(e),
        error: _formatError(e),
      );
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
        final updated = currentOverview.copyWith(liveShareEnabled: confirmed);
        state = state.copyWith(
          overview: updated,
          clearError: true,
        );
        await _saveSnapshot(updated);
      }
      return true;
    } catch (e) {
      if (!mounted) return false;
      final rollbackOverview = state.overview;
      state = state.copyWith(
        overview: rollbackOverview?.copyWith(liveShareEnabled: previousEnabled),
        isOfflineNotice: _isNetworkError(e),
        error: _formatError(e),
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
        isOfflineNotice: _isNetworkError(e),
        error: _formatError(e),
      );
      return null;
    }
  }
}

final guardianControllerProvider =
    StateNotifierProvider<GuardianController, GuardianState>((ref) {
  return GuardianController(ref);
});
