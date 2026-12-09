import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../core/network/api_config.dart';
import '../../domain/models/guardian.dart';
import '../../domain/services/sms_recipient_resolver.dart';

class OfflineSmsRecipientsSnapshot {
  final List<String> guardianPhones;
  final List<String> emergencyContactPhones;
  final Map<String, String> watchedWardPhones;
  final String? commandCenterSmsNumber;

  const OfflineSmsRecipientsSnapshot({
    this.guardianPhones = const [],
    this.emergencyContactPhones = const [],
    this.watchedWardPhones = const {},
    this.commandCenterSmsNumber,
  });

  List<String> resolveAllSosRecipients() {
    return SmsRecipientResolver.resolveUniqueRecipients(
      guardianPhones: guardianPhones,
      emergencyContactPhones: emergencyContactPhones,
      commandCenterPhone: commandCenterSmsNumber,
    );
  }
}

abstract class OfflineSmsRecipientCache {
  Future<void> saveFromOverview(GuardianNetworkOverview overview);

  Future<OfflineSmsRecipientsSnapshot> loadSnapshot();
}

class PrefsOfflineSmsRecipientCache implements OfflineSmsRecipientCache {
  static const String prefsKey = 'rahbar_offline_sms_recipients_v1';

  final Future<SharedPreferences> Function()? _prefsLoader;
  final String? Function() _commandCenterPhoneResolver;

  OfflineSmsRecipientsSnapshot? _memorySnapshot;

  PrefsOfflineSmsRecipientCache({
    Future<SharedPreferences> Function()? prefsLoader,
    String? Function()? commandCenterPhoneResolver,
  })  : _prefsLoader = prefsLoader,
        _commandCenterPhoneResolver =
            commandCenterPhoneResolver ?? (() => ApiConfig.commandCenterSmsNumber);

  @override
  Future<void> saveFromOverview(GuardianNetworkOverview overview) async {
    final guardianPhones = <String>[];
    for (final link in overview.myGuardians) {
      if (!link.isAccepted) continue;
      final normalized = SmsRecipientResolver.normalizePhone(link.smsPhoneNumber);
      if (normalized != null && !guardianPhones.contains(normalized)) {
        guardianPhones.add(normalized);
      }
    }

    final contactPhones = <String>[];
    for (final contact in overview.emergencyContacts) {
      final normalized =
          SmsRecipientResolver.normalizePhone(contact.phoneNumber);
      if (normalized != null && !contactPhones.contains(normalized)) {
        contactPhones.add(normalized);
      }
    }

    final wardPhones = <String, String>{};
    for (final ward in overview.watchedWards) {
      if (!ward.isAccepted) continue;
      final normalized = SmsRecipientResolver.normalizePhone(ward.smsPhoneNumber);
      if (normalized != null) {
        wardPhones[ward.requesterUserId] = normalized;
      }
    }

    final commandPhone =
        SmsRecipientResolver.normalizePhone(_commandCenterPhoneResolver());
    final snapshot = OfflineSmsRecipientsSnapshot(
      guardianPhones: List<String>.unmodifiable(guardianPhones),
      emergencyContactPhones: List<String>.unmodifiable(contactPhones),
      watchedWardPhones: Map<String, String>.unmodifiable(wardPhones),
      commandCenterSmsNumber: commandPhone,
    );
    _memorySnapshot = snapshot;

    try {
      final prefs =
          await (_prefsLoader?.call() ?? SharedPreferences.getInstance());
      await prefs.setString(
        prefsKey,
        jsonEncode(<String, dynamic>{
          'guardianPhones': snapshot.guardianPhones,
          'emergencyContactPhones': snapshot.emergencyContactPhones,
          'watchedWardPhones': snapshot.watchedWardPhones,
          if (snapshot.commandCenterSmsNumber != null)
            'commandCenterSmsNumber': snapshot.commandCenterSmsNumber,
        }),
      );
    } catch (_) {
      // Safe fallback when SharedPreferences is unavailable in isolated tests.
    }
  }

  @override
  Future<OfflineSmsRecipientsSnapshot> loadSnapshot() async {
    final cached = _memorySnapshot;
    if (cached != null) return cached;

    final commandFallback =
        SmsRecipientResolver.normalizePhone(_commandCenterPhoneResolver());
    try {
      final prefs =
          await (_prefsLoader?.call() ?? SharedPreferences.getInstance());
      final raw = prefs.getString(prefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          final guardianPhones = (decoded['guardianPhones'] as List<dynamic>? ?? const [])
              .map((e) => e.toString())
              .toList(growable: false);
          final contactPhones =
              (decoded['emergencyContactPhones'] as List<dynamic>? ?? const [])
                  .map((e) => e.toString())
                  .toList(growable: false);
          final rawWards = decoded['watchedWardPhones'];
          final wards = <String, String>{};
          if (rawWards is Map) {
            for (final entry in rawWards.entries) {
              wards[entry.key.toString()] = entry.value.toString();
            }
          }
          final storedCommand = decoded['commandCenterSmsNumber']?.toString();
          final snapshot = OfflineSmsRecipientsSnapshot(
            guardianPhones: guardianPhones,
            emergencyContactPhones: contactPhones,
            watchedWardPhones: Map<String, String>.unmodifiable(wards),
            commandCenterSmsNumber: commandFallback ?? storedCommand,
          );
          _memorySnapshot = snapshot;
          return snapshot;
        }
      }
    } catch (_) {}

    return OfflineSmsRecipientsSnapshot(
      commandCenterSmsNumber: commandFallback,
    );
  }
}

class InMemoryOfflineSmsRecipientCache implements OfflineSmsRecipientCache {
  OfflineSmsRecipientsSnapshot snapshot;

  InMemoryOfflineSmsRecipientCache([
    this.snapshot = const OfflineSmsRecipientsSnapshot(),
  ]);

  @override
  Future<void> saveFromOverview(GuardianNetworkOverview overview) async {
    final guardianPhones = <String>[];
    for (final link in overview.myGuardians) {
      if (!link.isAccepted) continue;
      final normalized = SmsRecipientResolver.normalizePhone(link.smsPhoneNumber);
      if (normalized != null && !guardianPhones.contains(normalized)) {
        guardianPhones.add(normalized);
      }
    }
    final contactPhones = <String>[];
    for (final contact in overview.emergencyContacts) {
      final normalized =
          SmsRecipientResolver.normalizePhone(contact.phoneNumber);
      if (normalized != null && !contactPhones.contains(normalized)) {
        contactPhones.add(normalized);
      }
    }
    final wardPhones = <String, String>{};
    for (final ward in overview.watchedWards) {
      if (!ward.isAccepted) continue;
      final normalized = SmsRecipientResolver.normalizePhone(ward.smsPhoneNumber);
      if (normalized != null) {
        wardPhones[ward.requesterUserId] = normalized;
      }
    }
    snapshot = OfflineSmsRecipientsSnapshot(
      guardianPhones: List<String>.unmodifiable(guardianPhones),
      emergencyContactPhones: List<String>.unmodifiable(contactPhones),
      watchedWardPhones: Map<String, String>.unmodifiable(wardPhones),
      commandCenterSmsNumber: snapshot.commandCenterSmsNumber,
    );
  }

  @override
  Future<OfflineSmsRecipientsSnapshot> loadSnapshot() async => snapshot;
}
