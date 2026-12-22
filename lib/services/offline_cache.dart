import 'dart:convert';

import 'package:fleet_monitor/constant/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Last-good API responses, kept so a dropped connection shows the fleet,
/// alerts, recent trails, and last report instead of an error screen.
///
/// It stores the RAW response payload rather than bespoke serializers so
/// replaying through `fromJson` cannot drift when new server fields are added.
class OfflineCache {
  const OfflineCache._();

  static const String _keyPrefix = 'offline_';
  static const String _vehicleListKey = 'offline_vehicle_list_v1';
  static const String _vehicleTrackPrefix = 'offline_vehicle_track_v1_';
  static const String _tripTrailPrefix = 'offline_trip_trail_v1_';
  static const String _alertsListPrefix = 'offline_alerts_list_v1_';
  static const String _reportPrefix = 'offline_report_v1_';
  static const String _documentsKey = 'offline_documents_v1';
  static const String _stampSuffix = '_at';

  /// Long enough to cover an overnight app restart with weak signal.
  static const Duration maxAge = Duration(hours: 12);

  static Future<void> _write(String key, Map<String, dynamic> body) async {
    try {
      await LocalStorage.setValue(key, jsonEncode(body));
      await LocalStorage.setValue(
        '$key$_stampSuffix',
        DateTime.now().millisecondsSinceEpoch.toString(),
      );
    } catch (_) {
      // Caching is best-effort: never let it break a successful fetch.
    }
  }

  static Future<Map<String, dynamic>?> _read(String key) async {
    try {
      final raw = await LocalStorage.readValue(key);
      if (raw == null || raw.isEmpty) return null;
      final stamp =
          int.tryParse(await LocalStorage.readValue('$key$_stampSuffix') ?? '');
      if (stamp == null) return null;
      final age = DateTime.now()
          .difference(DateTime.fromMillisecondsSinceEpoch(stamp));
      if (age.isNegative || age > maxAge) return null;
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Age of a cached entry, for telling the user how stale the screen is.
  static Future<Duration?> _ageOf(String key) async {
    final stamp =
        int.tryParse(await LocalStorage.readValue('$key$_stampSuffix') ?? '');
    if (stamp == null) return null;
    final age =
        DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(stamp));
    return age.isNegative ? Duration.zero : age;
  }

  static Future<void> saveVehicleList(Map<String, dynamic> body) =>
      _write(_vehicleListKey, body);

  static Future<Map<String, dynamic>?> readVehicleList() =>
      _read(_vehicleListKey);

  static Future<Duration?> vehicleListAge() => _ageOf(_vehicleListKey);

  static Future<void> saveVehicleTrack(String imei, Map<String, dynamic> body) =>
      _write('$_vehicleTrackPrefix$imei', body);

  static Future<Map<String, dynamic>?> readVehicleTrack(String imei) =>
      _read('$_vehicleTrackPrefix$imei');

  static Future<void> saveTripTrail(
    String imei,
    String dayKey,
    Map<String, dynamic> body,
  ) =>
      _write('$_tripTrailPrefix${imei}_$dayKey', body);

  static Future<Map<String, dynamic>?> readTripTrail(
    String imei,
    String dayKey,
  ) =>
      _read('$_tripTrailPrefix${imei}_$dayKey');

  static Future<void> saveAlerts(String scopeKey, Map<String, dynamic> body) =>
      _write('$_alertsListPrefix$scopeKey', body);

  static Future<Map<String, dynamic>?> readAlerts(String scopeKey) =>
      _read('$_alertsListPrefix$scopeKey');

  static Future<void> saveReport(String scopeKey, Map<String, dynamic> body) =>
      _write('$_reportPrefix$scopeKey', body);

  static Future<Map<String, dynamic>?> readReport(String scopeKey) =>
      _read('$_reportPrefix$scopeKey');

  static Future<void> saveDocuments(Map<String, dynamic> body) =>
      _write(_documentsKey, body);

  static Future<Map<String, dynamic>?> readDocuments() => _read(_documentsKey);

  /// Drop every cached payload on logout so the next user never sees the
  /// previous user's vehicles, alerts, tracks, reports, or documents.
  static Future<void> clear() async {
    try {
      final storage = await SharedPreferences.getInstance();
      final keys = storage
          .getKeys()
          .where((k) => k.startsWith(_keyPrefix))
          .toList(growable: false);
      for (final k in keys) {
        await storage.remove(k);
      }
    } catch (_) {
      await LocalStorage.clearValue(_vehicleListKey);
      await LocalStorage.clearValue('$_vehicleListKey$_stampSuffix');
    }
  }
}
