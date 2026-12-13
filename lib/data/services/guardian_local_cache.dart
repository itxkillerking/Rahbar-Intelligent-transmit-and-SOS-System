import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/models/guardian.dart';

class PendingEmergencyContactCreate {
  final String tempId;
  final String name;
  final String phoneNumber;
  final String relationship;
  final DateTime createdAt;

  const PendingEmergencyContactCreate({
    required this.tempId,
    required this.name,
    required this.phoneNumber,
    required this.relationship,
    required this.createdAt,
  });

  NonRahbarEmergencyContact toContact() {
    return NonRahbarEmergencyContact(
      id: tempId,
      name: name,
      phoneNumber: phoneNumber,
      relationship: relationship,
      createdAt: createdAt,
    );
  }

  factory PendingEmergencyContactCreate.fromJson(Map<String, dynamic> json) {
    return PendingEmergencyContactCreate(
      tempId: (json['temp_id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      phoneNumber: (json['phone_number'] ?? '').toString(),
      relationship: (json['relationship'] ?? '').toString(),
      createdAt: DateTime.parse(json['created_at'] as String).toUtc(),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'temp_id': tempId,
      'name': name,
      'phone_number': phoneNumber,
      'relationship': relationship,
      'created_at': createdAt.toUtc().toIso8601String(),
    };
  }
}

class GuardianCachedSnapshot {
  final GuardianNetworkOverview? overview;
  final List<PendingEmergencyContactCreate> pendingCreates;
  final List<String> pendingDeletes;

  const GuardianCachedSnapshot({
    this.overview,
    this.pendingCreates = const <PendingEmergencyContactCreate>[],
    this.pendingDeletes = const <String>[],
  });

  factory GuardianCachedSnapshot.fromJson(Map<String, dynamic> json) {
    final rawOverview = json['overview'];
    final overview = rawOverview is Map<String, dynamic>
        ? GuardianNetworkOverview.fromJson(rawOverview)
        : null;

    final rawCreates = json['pending_creates'];
    final creates = rawCreates is List
        ? rawCreates
            .whereType<Map<String, dynamic>>()
            .map(PendingEmergencyContactCreate.fromJson)
            .toList(growable: false)
        : const <PendingEmergencyContactCreate>[];

    final rawDeletes = json['pending_deletes'];
    final deletes = rawDeletes is List
        ? rawDeletes.map((e) => e.toString()).toList(growable: false)
        : const <String>[];

    return GuardianCachedSnapshot(
      overview: overview,
      pendingCreates: creates,
      pendingDeletes: deletes,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      if (overview != null) 'overview': overview!.toJson(),
      'pending_creates':
          pendingCreates.map((e) => e.toJson()).toList(growable: false),
      'pending_deletes': pendingDeletes,
    };
  }
}

abstract class GuardianLocalCache {
  Future<String> resolveScope();

  Future<GuardianCachedSnapshot?> load({String? scope});

  Future<void> save(GuardianCachedSnapshot snapshot, {String? scope});

  Future<void> clearScope({String? scope});

  Future<void> clearAll();
}

class PrefsGuardianLocalCache implements GuardianLocalCache {
  static const String prefsKeyPrefix = 'rahbar_guardian_network_cache_v1_';

  final Future<SharedPreferences> Function()? _prefsLoader;
  final Future<String> Function()? _scopeResolver;
  final Map<String, GuardianCachedSnapshot> _memoryFallback =
      <String, GuardianCachedSnapshot>{};

  PrefsGuardianLocalCache({
    Future<SharedPreferences> Function()? prefsLoader,
    Future<String> Function()? scopeResolver,
  })  : _prefsLoader = prefsLoader,
        _scopeResolver = scopeResolver;

  static String sanitizeScope(String? raw) {
    final trimmed = (raw ?? '').trim();
    if (trimmed.isEmpty) return 'local_anonymous';
    return trimmed.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
  }

  @override
  Future<String> resolveScope() async {
    try {
      final raw = await _scopeResolver?.call();
      return sanitizeScope(raw);
    } catch (_) {
      return 'local_anonymous';
    }
  }

  @override
  Future<GuardianCachedSnapshot?> load({String? scope}) async {
    final resolvedScope = sanitizeScope(scope ?? await resolveScope());
    final inMem = _memoryFallback[resolvedScope];
    if (inMem != null) return inMem;

    try {
      final prefs =
          await (_prefsLoader?.call() ?? SharedPreferences.getInstance());
      final raw = prefs.getString('$prefsKeyPrefix$resolvedScope');
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final snapshot = GuardianCachedSnapshot.fromJson(decoded);
        _memoryFallback[resolvedScope] = snapshot;
        return snapshot;
      }
    } catch (_) {}
    return null;
  }

  @override
  Future<void> save(GuardianCachedSnapshot snapshot, {String? scope}) async {
    final resolvedScope = sanitizeScope(scope ?? await resolveScope());
    _memoryFallback[resolvedScope] = snapshot;
    try {
      final prefs =
          await (_prefsLoader?.call() ?? SharedPreferences.getInstance());
      await prefs.setString(
        '$prefsKeyPrefix$resolvedScope',
        jsonEncode(snapshot.toJson()),
      );
    } catch (_) {}
  }

  @override
  Future<void> clearScope({String? scope}) async {
    final resolvedScope = sanitizeScope(scope ?? await resolveScope());
    _memoryFallback.remove(resolvedScope);
    try {
      final prefs =
          await (_prefsLoader?.call() ?? SharedPreferences.getInstance());
      await prefs.remove('$prefsKeyPrefix$resolvedScope');
    } catch (_) {}
  }

  @override
  Future<void> clearAll() async {
    _memoryFallback.clear();
    try {
      final prefs =
          await (_prefsLoader?.call() ?? SharedPreferences.getInstance());
      final keysToRemove = prefs
          .getKeys()
          .where((k) => k.startsWith(prefsKeyPrefix))
          .toList(growable: false);
      for (final key in keysToRemove) {
        await prefs.remove(key);
      }
    } catch (_) {}
  }
}

class InMemoryGuardianLocalCache implements GuardianLocalCache {
  final Map<String, GuardianCachedSnapshot> _store =
      <String, GuardianCachedSnapshot>{};
  String activeScope;

  InMemoryGuardianLocalCache({this.activeScope = 'test_user'});

  @override
  Future<String> resolveScope() async =>
      PrefsGuardianLocalCache.sanitizeScope(activeScope);

  @override
  Future<GuardianCachedSnapshot?> load({String? scope}) async {
    final key = PrefsGuardianLocalCache.sanitizeScope(scope ?? activeScope);
    return _store[key];
  }

  @override
  Future<void> save(GuardianCachedSnapshot snapshot, {String? scope}) async {
    final key = PrefsGuardianLocalCache.sanitizeScope(scope ?? activeScope);
    _store[key] = snapshot;
  }

  @override
  Future<void> clearScope({String? scope}) async {
    final key = PrefsGuardianLocalCache.sanitizeScope(scope ?? activeScope);
    _store.remove(key);
  }

  @override
  Future<void> clearAll() async {
    _store.clear();
  }
}
