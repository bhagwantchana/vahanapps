import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:fleet_monitor/constant/api.dart';
import 'package:fleet_monitor/constant/preferences.dart';
import 'package:fleet_monitor/constant/preferences_key.dart';
import 'package:fleet_monitor/models/route_stop_model.dart';
import 'package:fleet_monitor/models/single_track_model.dart';
import 'package:fleet_monitor/models/vehicle_track_point.dart';
import 'package:fleet_monitor/models/vehicle_settings_model.dart';
import 'package:fleet_monitor/networks/network_api.dart';
import 'package:fleet_monitor/services/offline_cache.dart';
import 'package:flutter/foundation.dart';

class SingleTrackRepository {
  final NetworkApi _networkApi = NetworkApi();

  Future<String> _getToken() async {
    return await LocalStorage.readValue(PreferencesKey.token) ?? '';
  }

  /// Stable per-install key used to scope private parent home pins on shared
  /// logins without leaking them across phones or losing them on FCM rotation.
  Future<String> _getParentDeviceKey() async {
    final existing =
        await LocalStorage.readValue(PreferencesKey.parentPinDeviceKey) ?? '';
    if (existing.length >= 8) return existing;
    final rng = math.Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    final generated =
        bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    await LocalStorage.setValue(PreferencesKey.parentPinDeviceKey, generated);
    return generated;
  }

  String _platformName() {
    if (kIsWeb) return 'web';
    return defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';
  }

  Future<SingleTrackModel> fetchVehicleTrack(String imei) async {
    try {
      final response = await _networkApi.sendRequest.post(
        AppUrl.vehicleTrack,
        data: FormData.fromMap(<String, dynamic>{'imei': imei}),
        options: NetworkApi.buildOptions(authToken: await _getToken()),
      );

      final apiResponse = ApiResponse.fromResponse(response);
      if (apiResponse.flag == 0) {
        throw Exception(apiResponse.message);
      }

      final body = response.data as Map<String, dynamic>;
      unawaited(OfflineCache.saveVehicleTrack(imei, body));
      return SingleTrackModel.fromJson(body);
    } catch (error) {
      if (NetworkApi.isNetworkFailure(error)) {
        final cached = await OfflineCache.readVehicleTrack(imei);
        if (cached != null) {
          return SingleTrackModel.fromJson(cached);
        }
      }
      throw Exception(NetworkApi.parseError(error));
    }
  }

  List<VehicleTrackPoint> _parseTrackPoints(Map<String, dynamic> data) {
    final points = <VehicleTrackPoint>[];
    final rawData = data['data'];
    if (rawData is List) {
      for (final item in rawData) {
        if (item is Map<String, dynamic>) {
          final point = VehicleTrackPoint.fromJson(item);
          if (point.hasPoint) {
            points.add(point);
          }
        }
      }
    }
    return points;
  }

  Future<List<VehicleTrackPoint>> fetchTripHistoryTrail({
    required String imei,
    required DateTime from,
    required DateTime to,
  }) async {
    final dayKey =
        '${from.year}-${from.month}-${from.day}_${to.year}-${to.month}-${to.day}';
    try {
      final response = await _networkApi.sendRequest.post(
        AppUrl.tripHistory,
        data: FormData.fromMap(<String, dynamic>{
          'imei': imei,
          // "YYYY-MM-DD HH:mm:ss" (no T / microseconds) to match the server's
          // DATETIME column and avoid STRICT sql_mode rejection.
          'from_date': from.toIso8601String().split('.').first.replaceFirst('T', ' '),
          'to_date': to.toIso8601String().split('.').first.replaceFirst('T', ' '),
        }),
        options: NetworkApi.buildOptions(authToken: await _getToken()),
      );

      final apiResponse = ApiResponse.fromResponse(response);
      if (apiResponse.flag == 0) {
        throw Exception(apiResponse.message);
      }

      final data = response.data as Map<String, dynamic>;
      unawaited(OfflineCache.saveTripTrail(imei, dayKey, data));
      return _parseTrackPoints(data);
    } catch (error) {
      if (NetworkApi.isNetworkFailure(error)) {
        final cached = await OfflineCache.readTripTrail(imei, dayKey);
        if (cached != null) {
          return _parseTrackPoints(cached);
        }
      }
      throw Exception(NetworkApi.parseError(error));
    }
  }

  Future<VehicleSettingsModel> updateVehicleSettings(
    Map<String, dynamic> payload,
  ) async {
    try {
      final response = await _networkApi.sendRequest.post(
        AppUrl.updateVehicleSettings,
        data: FormData.fromMap(payload),
        options: NetworkApi.buildOptions(authToken: await _getToken()),
      );

      final apiResponse = ApiResponse.fromResponse(response);
      if (apiResponse.flag == 0) {
        throw Exception(apiResponse.message);
      }

      final data = response.data as Map<String, dynamic>;
      return VehicleSettingsModel.fromJson(
        Map<String, dynamic>.from(
          data['data'] as Map? ?? const <String, dynamic>{},
        ),
      );
    } catch (error) {
      throw Exception(NetworkApi.parseError(error));
    }
  }

  Future<VehicleSettingsModel> sendEngineCommand({
    required int vehicleId,
    required String imei,
    required String action,
  }) async {
    try {
      final response = await _networkApi.sendRequest.post(
        AppUrl.engineCommand,
        data: FormData.fromMap(<String, dynamic>{
          'vehicle_id': vehicleId.toString(),
          'imei': imei,
          'action': action,
        }),
        options: NetworkApi.buildOptions(authToken: await _getToken()),
      );

      final apiResponse = ApiResponse.fromResponse(response);
      if (apiResponse.flag == 0) {
        throw Exception(apiResponse.message);
      }

      final data = response.data as Map<String, dynamic>;
      final payload = Map<String, dynamic>.from(
        ((data['data'] as Map?)?['settings'] as Map?) ?? const <String, dynamic>{},
      );
      return VehicleSettingsModel.fromJson(payload);
    } catch (error) {
      throw Exception(NetworkApi.parseError(error));
    }
  }

  // ── "Mera Stop" / ETA-to-stop ─────────────────────────────────────────────

  Future<List<TimelineEvent>> fetchDayTimeline({
    required int vehicleId,
    required String imei,
  }) async {
    try {
      final response = await _networkApi.sendRequest.post(
        AppUrl.dayTimeline,
        data: FormData.fromMap(<String, dynamic>{
          'vehicle_id': vehicleId.toString(),
          'imei': imei,
        }),
        options: NetworkApi.buildOptions(authToken: await _getToken()),
      );
      final apiResponse = ApiResponse.fromResponse(response);
      if (apiResponse.flag == 0) {
        throw Exception(apiResponse.message);
      }
      final data = response.data as Map<String, dynamic>;
      final events = <TimelineEvent>[];
      final list = (data['data'] as Map?)?['events'];
      if (list is List) {
        for (final item in list) {
          if (item is Map<String, dynamic>) {
            events.add(TimelineEvent.fromJson(item));
          }
        }
      }
      return events;
    } catch (_) {
      // The day story is a bonus card, never an error state.
      return <TimelineEvent>[];
    }
  }

  Future<RouteStopsBundle> fetchRouteStopsBundle(String imei) async {
    try {
      final deviceKey = await _getParentDeviceKey();
      final response = await _networkApi.sendRequest.post(
        AppUrl.routeStops,
        data: FormData.fromMap(<String, dynamic>{
          'imei': imei,
          'device_key': deviceKey,
        }),
        options: NetworkApi.buildOptions(authToken: await _getToken()),
      );
      final apiResponse = ApiResponse.fromResponse(response);
      if (apiResponse.flag == 0) {
        throw Exception(apiResponse.message);
      }
      final body = Map<String, dynamic>.from(
        (response.data as Map?) ?? const <String, dynamic>{},
      );
      return RouteStopsBundle.fromApiResponse(body);
    } catch (error) {
      throw Exception(NetworkApi.parseError(error));
    }
  }

  Future<List<RouteStop>> fetchRouteStops(String imei) async {
    final bundle = await fetchRouteStopsBundle(imei);
    return bundle.stops;
  }

  Future<List<StopSkipRecord>> skipStopToday({
    required String imei,
    required int stopId,
    required bool skip,
    String shift = 'all',
    String note = '',
  }) async {
    try {
      final deviceKey = await _getParentDeviceKey();
      final response = await _networkApi.sendRequest.post(
        AppUrl.skipStopToday,
        data: FormData.fromMap(<String, dynamic>{
          'imei': imei,
          'stop_id': stopId,
          'device_key': deviceKey,
          'skip': skip ? 1 : 0,
          'shift': shift,
          'note': note.trim(),
        }),
        options: NetworkApi.buildOptions(authToken: await _getToken()),
      );
      final apiResponse = ApiResponse.fromResponse(response);
      if (apiResponse.flag == 0) {
        throw Exception(apiResponse.message);
      }
      final body = Map<String, dynamic>.from(
        (response.data as Map?) ?? const <String, dynamic>{},
      );
      final data = body['data'];
      final skips = <StopSkipRecord>[];
      if (data is Map && data['my_skips'] is List) {
        for (final item in data['my_skips'] as List) {
          if (item is Map) {
            skips.add(
              StopSkipRecord.fromJson(Map<String, dynamic>.from(item)),
            );
          }
        }
      }
      return skips;
    } catch (error) {
      throw Exception(NetworkApi.parseError(error));
    }
  }

  Future<BusDelayBanner?> broadcastBusDelay({
    required String imei,
    int delayMinutes = 15,
    String reason = '',
    bool clear = false,
  }) async {
    try {
      final response = await _networkApi.sendRequest.post(
        AppUrl.broadcastBusDelay,
        data: FormData.fromMap(<String, dynamic>{
          'imei': imei,
          'clear': clear ? 1 : 0,
          if (!clear) ...<String, dynamic>{
            'delay_minutes': delayMinutes,
            'reason': reason.trim(),
          },
        }),
        options: NetworkApi.buildOptions(authToken: await _getToken()),
      );
      final apiResponse = ApiResponse.fromResponse(response);
      if (apiResponse.flag == 0) {
        throw Exception(apiResponse.message);
      }
      final body = Map<String, dynamic>.from(
        (response.data as Map?) ?? const <String, dynamic>{},
      );
      final data = body['data'];
      if (data is Map && data['active_delay'] is Map) {
        return BusDelayBanner.fromJson(
          Map<String, dynamic>.from(data['active_delay'] as Map),
        );
      }
      return null;
    } catch (error) {
      throw Exception(NetworkApi.parseError(error));
    }
  }

  Future<StopEta> fetchStopEta(String imei, int stopId) async {
    try {
      final deviceKey = await _getParentDeviceKey();
      final response = await _networkApi.sendRequest.post(
        AppUrl.stopEta,
        data: FormData.fromMap(<String, dynamic>{
          'imei': imei,
          'stop_id': stopId,
          'device_key': deviceKey,
        }),
        options: NetworkApi.buildOptions(authToken: await _getToken()),
      );
      final apiResponse = ApiResponse.fromResponse(response);
      if (apiResponse.flag == 0) {
        throw Exception(apiResponse.message);
      }
      final data = response.data as Map<String, dynamic>;
      return StopEta.fromJson(
        Map<String, dynamic>.from((data['data'] as Map?) ?? const {}),
      );
    } catch (error) {
      throw Exception(NetworkApi.parseError(error));
    }
  }

  /// Subscribe/unsubscribe THIS PHONE to "bus is near" pushes for a stop.
  /// Keyed by the phone's FCM token because parents share one login — the
  /// token is the only per-parent identity that exists.
  /// A public watch-this-vehicle URL, valid for [hours]. The server owns the
  /// token and its expiry; the app only relays the link into WhatsApp/SMS.
  Future<String> createLiveShare({required int vehicleId, int hours = 4}) async {
    final token = await LocalStorage.readValue(PreferencesKey.token) ?? '';
    final response = await _networkApi.sendRequest.post(
      AppUrl.createLiveShare,
      data: FormData.fromMap(<String, dynamic>{
        'vehicle_id': vehicleId,
        'hours': hours,
      }),
      options: NetworkApi.buildOptions(authToken: token),
    );
    final api = ApiResponse.fromResponse(response);
    if (api.flag == 0) throw Exception(api.message);
    final data = (response.data as Map<String, dynamic>)['data'] as Map<String, dynamic>;
    return (data['url'] ?? '').toString();
  }

  Future<void> setStopAlert({
    required String imei,
    required int stopId,
    required bool enable,
    int leadMetres = 0,
  }) async {
    final fcmToken = await LocalStorage.readValue(PreferencesKey.fcmToken) ?? '';
    if (fcmToken.isEmpty) {
      throw Exception('Notification token not ready yet');
    }
    try {
      final deviceKey = await _getParentDeviceKey();
      final response = await _networkApi.sendRequest.post(
        AppUrl.setStopAlert,
        data: FormData.fromMap(<String, dynamic>{
          'imei': imei,
          'stop_id': stopId,
          'fcm_token': fcmToken,
          'device_key': deviceKey,
          'enable': enable ? 1 : 0,
          'lead_metres': leadMetres,
          'platform': _platformName(),
        }),
        options: NetworkApi.buildOptions(authToken: await _getToken()),
      );
      final apiResponse = ApiResponse.fromResponse(response);
      if (apiResponse.flag == 0) {
        throw Exception(apiResponse.message);
      }
    } catch (error) {
      throw Exception(NetworkApi.parseError(error));
    }
  }

  /// Save or move this phone's private parent home pin for [imei].
  Future<RouteStop> saveParentPin({
    required String imei,
    required double latitude,
    required double longitude,
    String name = 'My Home',
    int leadMetres = 0,
    bool enableAlert = false,
  }) async {
    try {
      final deviceKey = await _getParentDeviceKey();
      final fcmToken =
          await LocalStorage.readValue(PreferencesKey.fcmToken) ?? '';
      final response = await _networkApi.sendRequest.post(
        AppUrl.saveParentPin,
        data: FormData.fromMap(<String, dynamic>{
          'imei': imei,
          'device_key': deviceKey,
          'latitude': latitude,
          'longitude': longitude,
          'name': name.trim().isEmpty ? 'My Home' : name.trim(),
          if (enableAlert && fcmToken.isNotEmpty) ...<String, dynamic>{
            'fcm_token': fcmToken,
            'enable': 1,
            'lead_metres': leadMetres,
            'platform': _platformName(),
          },
        }),
        options: NetworkApi.buildOptions(authToken: await _getToken()),
      );
      final apiResponse = ApiResponse.fromResponse(response);
      if (apiResponse.flag == 0) {
        throw Exception(apiResponse.message);
      }
      final body = response.data as Map<String, dynamic>;
      return RouteStop.fromJson(
        Map<String, dynamic>.from((body['data'] as Map?) ?? const {}),
      );
    } catch (error) {
      throw Exception(NetworkApi.parseError(error));
    }
  }

  /// Delete this phone's private parent home pin for [imei].
  Future<void> deleteParentPin({required String imei}) async {
    try {
      final deviceKey = await _getParentDeviceKey();
      final response = await _networkApi.sendRequest.post(
        AppUrl.deleteParentPin,
        data: FormData.fromMap(<String, dynamic>{
          'imei': imei,
          'device_key': deviceKey,
        }),
        options: NetworkApi.buildOptions(authToken: await _getToken()),
      );
      final apiResponse = ApiResponse.fromResponse(response);
      if (apiResponse.flag == 0) {
        throw Exception(apiResponse.message);
      }
    } catch (error) {
      throw Exception(NetworkApi.parseError(error));
    }
  }

  /// Daily stop & parent-pin drop verification report for [imei] on [date].
  Future<StopVisitReport> fetchStopVisitReport({
    required String imei,
    String? date,
  }) async {
    try {
      final deviceKey = await _getParentDeviceKey();
      final response = await _networkApi.sendRequest.post(
        AppUrl.stopVisitReport,
        data: FormData.fromMap(<String, dynamic>{
          'imei': imei,
          'device_key': deviceKey,
          if (date != null && date.isNotEmpty) 'date': date,
        }),
        options: NetworkApi.buildOptions(authToken: await _getToken()),
      );
      final apiResponse = ApiResponse.fromResponse(response);
      if (apiResponse.flag == 0) {
        return StopVisitReport(date: date ?? '', stops: const <StopVisitEntry>[]);
      }
      final body = Map<String, dynamic>.from(
        (response.data as Map?) ?? const <String, dynamic>{},
      );
      final data = body['data'];
      if (data is Map) {
        return StopVisitReport.fromJson(Map<String, dynamic>.from(data));
      }
      return StopVisitReport(date: date ?? '', stops: const <StopVisitEntry>[]);
    } catch (_) {
      return StopVisitReport(date: date ?? '', stops: const <StopVisitEntry>[]);
    }
  }
}

/// One line of the parent's "today" story: the bus left / reached a stop /
/// finished a trip. Times come as server-local "HH:mm" out of the SQL
/// datetime; only the clock part is shown.
class TimelineEvent {
  const TimelineEvent({
    required this.time,
    required this.type,
    this.stopName = '',
    this.distanceKm,
    this.dwellSeconds,
    this.latitude,
    this.longitude,
  });

  factory TimelineEvent.fromJson(Map<String, dynamic> json) {
    final raw = (json['time'] ?? '').toString();
    return TimelineEvent(
      time: raw.length >= 16 ? raw.substring(11, 16) : raw,
      type: (json['type'] ?? '').toString(),
      stopName: (json['stop_name'] ?? '').toString(),
      distanceKm: json['distance_km'] == null
          ? null
          : double.tryParse(json['distance_km'].toString()),
      dwellSeconds: json['dwell_seconds'] == null
          ? null
          : int.tryParse(json['dwell_seconds'].toString()),
      latitude: json['latitude'] == null
          ? null
          : double.tryParse(json['latitude'].toString()),
      longitude: json['longitude'] == null
          ? null
          : double.tryParse(json['longitude'].toString()),
    );
  }

  final String time;
  final String type;
  final String stopName;
  final double? distanceKm;
  final int? dwellSeconds;
  final double? latitude;
  final double? longitude;
}
