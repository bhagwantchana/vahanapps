import 'dart:math' as math;

import 'package:fleet_monitor/models/model_helpers.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';
import 'package:latlong2/latlong.dart';

/// One stop on a vehicle's route, as defined (or mined from GPS history and
/// approved) in the superadmin panel — or a private home pin dropped by one
/// parent's phone (`visibility == 'private'`).
class RouteStop {
  const RouteStop({
    this.id = 0,
    this.name = '',
    this.latitude = 0,
    this.longitude = 0,
    this.seq = 0,
    this.radiusM = 120,
    this.source = 'manual',
    this.visibility = 'school',
  });

  final int id;
  final String name;
  final double latitude;
  final double longitude;
  final int seq;
  final int radiusM;
  final String source;
  final String visibility;

  bool get isParentPin =>
      visibility.toLowerCase() == 'private' || source.toLowerCase() == 'parent';

  factory RouteStop.fromJson(Map<String, dynamic> json) {
    final src = toStringValue(json['source']);
    final vis = toStringValue(json['visibility']);
    return RouteStop(
      id: toInt(json['id']),
      name: toStringValue(json['name']),
      latitude: toDouble(json['latitude']),
      longitude: toDouble(json['longitude']),
      seq: toInt(json['seq']),
      radiusM: toInt(json['radius_m']),
      source: src.isEmpty ? 'manual' : src,
      visibility: vis.isEmpty
          ? (src.toLowerCase() == 'parent' ? 'private' : 'school')
          : vis,
    );
  }

  /// What the picker shows when the school hasn't named the stop yet.
  String get displayName =>
      name.trim().isNotEmpty
          ? name.trim()
          : (isParentPin
              ? 'My Home Pin'
              : '${latitude.toStringAsFixed(4)}, ${longitude.toStringAsFixed(4)}');
}

/// The server's answer to "how many minutes away is the bus" — computed from
/// the bus's own previous days on this route (backtested: median error
/// 1.6 min, p90 6.1 min, biased slightly early — the safe direction).
class StopEta {
  const StopEta({
    this.etaMinutes,
    this.etaSeconds,
    this.basedOnDays = 0,
    this.reason = '',
    this.busUpdatedAt = '',
    this.busLat = 0,
    this.busLng = 0,
  });

  /// null = history can't answer right now; show "--", never a made-up number.
  final int? etaMinutes;
  final int? etaSeconds;
  final int basedOnDays;
  final String reason;
  final String busUpdatedAt;
  final double busLat;
  final double busLng;

  bool get hasEta => etaMinutes != null;
  bool get hasBusPosition => busLat != 0 || busLng != 0;

  factory StopEta.fromJson(Map<String, dynamic> json) {
    final eta = json['eta'];
    final bus = json['bus'];
    return StopEta(
      etaMinutes: eta is Map ? toInt(eta['eta_minutes']) : null,
      etaSeconds: eta is Map ? toInt(eta['eta_seconds']) : null,
      basedOnDays: eta is Map ? toInt(eta['based_on_days']) : 0,
      reason: toStringValue(json['reason']),
      busUpdatedAt: bus is Map ? toStringValue(bus['last_updated']) : '',
      busLat: bus is Map ? toDouble(bus['latitude']) : 0,
      busLng: bus is Map ? toDouble(bus['longitude']) : 0,
    );
  }
}

enum RouteShift { morning, afternoon }

class StopSkipRecord {
  const StopSkipRecord({
    required this.stopId,
    this.shift = 'all',
    this.note = '',
  });

  final int stopId;
  final String shift;
  final String note;

  factory StopSkipRecord.fromJson(Map<String, dynamic> json) {
    final s = toStringValue(json['shift']).toLowerCase();
    return StopSkipRecord(
      stopId: toInt(json['stop_id']),
      shift: (s == 'morning' || s == 'afternoon') ? s : 'all',
      note: toStringValue(json['student_note']),
    );
  }
}

class BusDelayBanner {
  const BusDelayBanner({
    this.id = 0,
    this.delayMinutes = 0,
    this.reason = '',
    this.createdAt = '',
    this.expiresAt = '',
  });

  final int id;
  final int delayMinutes;
  final String reason;
  final String createdAt;
  final String expiresAt;

  String get timeLabel =>
      createdAt.length >= 16 ? createdAt.substring(11, 16) : '';

  factory BusDelayBanner.fromJson(Map<String, dynamic> json) {
    return BusDelayBanner(
      id: toInt(json['id']),
      delayMinutes: toInt(json['delay_minutes']),
      reason: toStringValue(json['reason']),
      createdAt: toStringValue(json['created_at']),
      expiresAt: toStringValue(json['expires_at']),
    );
  }
}

class RouteStopsBundle {
  const RouteStopsBundle({
    this.stops = const <RouteStop>[],
    this.activeDelay,
    this.mySkips = const <StopSkipRecord>[],
    this.skipCountByStop = const <int, int>{},
  });

  final List<RouteStop> stops;
  final BusDelayBanner? activeDelay;
  final List<StopSkipRecord> mySkips;
  final Map<int, int> skipCountByStop;

  bool isStopSkipped(int? stopId) =>
      stopId != null && mySkips.any((s) => s.stopId == stopId);

  StopSkipRecord? skipFor(int? stopId) {
    if (stopId == null) return null;
    for (final s in mySkips) {
      if (s.stopId == stopId) return s;
    }
    return null;
  }

  factory RouteStopsBundle.fromApiResponse(Map<String, dynamic> body) {
    final stops = <RouteStop>[];
    if (body['data'] is List) {
      for (final item in body['data'] as List) {
        if (item is Map<String, dynamic>) {
          stops.add(RouteStop.fromJson(item));
        }
      }
    }

    BusDelayBanner? delay;
    if (body['active_delay'] is Map) {
      delay = BusDelayBanner.fromJson(
        Map<String, dynamic>.from(body['active_delay'] as Map),
      );
    }

    final skips = <StopSkipRecord>[];
    if (body['my_skips'] is List) {
      for (final item in body['my_skips'] as List) {
        if (item is Map) {
          skips.add(
            StopSkipRecord.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }

    final skipCounts = <int, int>{};
    if (body['skip_summary'] is List) {
      for (final item in body['skip_summary'] as List) {
        if (item is Map) {
          final sid = toInt(item['stop_id']);
          final cnt = toInt(item['skip_count']);
          if (sid > 0 && cnt > 0) {
            skipCounts[sid] = (skipCounts[sid] ?? 0) + cnt;
          }
        }
      }
    }

    return RouteStopsBundle(
      stops: stops,
      activeDelay: delay,
      mySkips: skips,
      skipCountByStop: skipCounts,
    );
  }
}

/// Live route progress for the parent/student status pill:
///   • Morning (1 → N pickup) vs Afternoon (N → 1 drop)
///   • Which stop the bus is currently at / closest to
///   • How many stops away the bus is from the parent's chosen stop/pin
class RouteProgress {
  const RouteProgress({
    required this.shift,
    this.nearestStop,
    this.atNearestStop = false,
    this.stopsAway,
    this.passedTarget = false,
    this.distanceToTargetM,
    this.schoolStopCount = 0,
  });

  final RouteShift shift;
  final RouteStop? nearestStop;
  final bool atNearestStop;
  final int? stopsAway;
  final bool passedTarget;
  final double? distanceToTargetM;
  final int schoolStopCount;

  bool get isMorning => shift == RouteShift.morning;

  static List<RouteStop> orderedSchoolStops(
    List<RouteStop> stops,
    RouteShift shift,
  ) {
    final school = stops.where((s) => !s.isParentPin).toList()
      ..sort((a, b) =>
          a.seq != b.seq ? a.seq.compareTo(b.seq) : a.id.compareTo(b.id));
    return shift == RouteShift.morning ? school : school.reversed.toList();
  }

  static RouteProgress compute({
    required List<RouteStop> stops,
    required double busLat,
    required double busLng,
    RouteStop? chosenStop,
    DateTime? now,
  }) {
    final clock = now ?? DateTime.now();
    final shift = clock.hour < 12 ? RouteShift.morning : RouteShift.afternoon;
    final ordered = orderedSchoolStops(stops, shift);
    final hasBus = busLat != 0 || busLng != 0;
    const distCalc = Distance();

    if (!hasBus) {
      return RouteProgress(
        shift: shift,
        schoolStopCount: ordered.length,
      );
    }

    final busPoint = LatLng(busLat, busLng);
    double? targetDist;
    if (chosenStop != null &&
        (chosenStop.latitude != 0 || chosenStop.longitude != 0)) {
      targetDist = distCalc.as(
        LengthUnit.Meter,
        busPoint,
        LatLng(chosenStop.latitude, chosenStop.longitude),
      );
    }

    if (ordered.isEmpty) {
      final atPin = targetDist != null &&
          chosenStop != null &&
          targetDist <= math.max(chosenStop.radiusM, 150);
      return RouteProgress(
        shift: shift,
        stopsAway: atPin ? 0 : null,
        distanceToTargetM: targetDist,
        schoolStopCount: 0,
      );
    }

    var nearestIdx = 0;
    var nearestDist = double.infinity;
    for (var i = 0; i < ordered.length; i++) {
      final s = ordered[i];
      final d = distCalc.as(
        LengthUnit.Meter,
        busPoint,
        LatLng(s.latitude, s.longitude),
      );
      if (d < nearestDist) {
        nearestDist = d;
        nearestIdx = i;
      }
    }
    final nearestStop = ordered[nearestIdx];
    final atNearest = nearestDist <= math.max(nearestStop.radiusM, 150);

    int? stopsAway;
    var passedTarget = false;
    if (chosenStop != null) {
      final targetRadius = math.max(chosenStop.radiusM, 150);
      if (targetDist != null && targetDist <= targetRadius) {
        stopsAway = 0;
      } else if (!chosenStop.isParentPin) {
        final targetIdx = ordered.indexWhere((s) => s.id == chosenStop.id);
        if (targetIdx >= 0) {
          if (nearestIdx < targetIdx) {
            stopsAway = targetIdx - nearestIdx;
          } else if (nearestIdx == targetIdx) {
            stopsAway = 1;
          } else {
            passedTarget = true;
          }
        }
      } else {
        // Private parent pin alongside school stops: infer approximate stops
        // away from the nearest school stop to the parent's home pin.
        final pinPoint = LatLng(chosenStop.latitude, chosenStop.longitude);
        var pinIdx = 0;
        var pinDist = double.infinity;
        for (var i = 0; i < ordered.length; i++) {
          final s = ordered[i];
          final d = distCalc.as(
            LengthUnit.Meter,
            pinPoint,
            LatLng(s.latitude, s.longitude),
          );
          if (d < pinDist) {
            pinDist = d;
            pinIdx = i;
          }
        }
        if (nearestIdx < pinIdx) {
          stopsAway = pinIdx - nearestIdx;
        } else if (nearestIdx == pinIdx) {
          stopsAway = 1;
        }
      }
    }

    return RouteProgress(
      shift: shift,
      nearestStop: nearestStop,
      atNearestStop: atNearest,
      stopsAway: stopsAway,
      passedTarget: passedTarget,
      distanceToTargetM: targetDist,
      schoolStopCount: ordered.length,
    );
  }
}

class StopVisitTime {
  const StopVisitTime({
    required this.time,
    required this.shift,
    required this.dwellSeconds,
  });

  final String time;
  final String shift;
  final int dwellSeconds;

  factory StopVisitTime.fromJson(Map<String, dynamic> json) {
    return StopVisitTime(
      time: (json['time'] ?? '').toString(),
      shift: (json['shift'] ?? 'morning').toString(),
      dwellSeconds: toInt(json['dwell_seconds']),
    );
  }
}

class StopVisitEntry {
  const StopVisitEntry({
    required this.stopId,
    required this.name,
    required this.status,
    required this.firstStopAt,
    required this.totalDwellSeconds,
    required this.visitCount,
    required this.isParentPin,
    this.visits = const <StopVisitTime>[],
    this.skipNote = '',
  });

  final int stopId;
  final String name;
  final String status; // stopped | passed | skipped | pending
  final String firstStopAt;
  final int totalDwellSeconds;
  final int visitCount;
  final bool isParentPin;
  final List<StopVisitTime> visits;
  final String skipNote;

  factory StopVisitEntry.fromJson(Map<String, dynamic> json) {
    final rawVisits = json['visits'];
    final visits = <StopVisitTime>[];
    if (rawVisits is List) {
      for (final item in rawVisits) {
        if (item is Map) {
          visits.add(StopVisitTime.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return StopVisitEntry(
      stopId: toInt(json['stop_id']),
      name: (json['name'] ?? '').toString(),
      status: (json['status'] ?? 'pending').toString(),
      firstStopAt: (json['first_stop_at'] ?? '').toString(),
      totalDwellSeconds: toInt(json['total_dwell_seconds']),
      visitCount: toInt(json['visit_count']),
      isParentPin: toInt(json['is_parent_pin']) == 1,
      visits: visits,
      skipNote: (json['skip_note'] ?? '').toString(),
    );
  }
}

class StopVisitReport {
  const StopVisitReport({
    required this.date,
    required this.stops,
  });

  final String date;
  final List<StopVisitEntry> stops;

  factory StopVisitReport.fromJson(Map<String, dynamic> json) {
    final rawStops = json['stops'];
    final stops = <StopVisitEntry>[];
    if (rawStops is List) {
      for (final item in rawStops) {
        if (item is Map) {
          stops.add(StopVisitEntry.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return StopVisitReport(
      date: (json['date'] ?? '').toString(),
      stops: stops,
    );
  }
}

enum SchoolGateState {
  atSchool,
  afternoonTrip,
  morningTrip,
  none,
}

/// Evaluates whether a school bus is currently inside its school compound
/// geofence (or a stop named school/campus/gate), or actively running its
/// morning/afternoon trip. Pure and testable.
class SchoolGateStatus {
  const SchoolGateStatus({
    required this.state,
    this.gateName = '',
    this.distanceToGateM,
  });

  final SchoolGateState state;
  final String gateName;
  final double? distanceToGateM;

  bool get hasBadge => state != SchoolGateState.none;

  static final RegExp _schoolNameRx = RegExp(
    r'\b(school|campus|gate|academy|convent|public|college)\b',
    caseSensitive: false,
  );

  static SchoolGateStatus evaluate({
    required VehicleRecord vehicle,
    required List<RouteStop> stops,
    required double busLat,
    required double busLng,
    DateTime? now,
  }) {
    final clock = now ?? DateTime.now();
    final hasBus = busLat != 0 || busLng != 0;
    const distCalc = Distance();

    double gateLat = 0;
    double gateLng = 0;
    double gateRadius = 0;
    String gateName = '';

    if (vehicle.geofenceRadius > 0 &&
        (vehicle.geofenceLat != 0 || vehicle.geofenceLng != 0)) {
      gateLat = vehicle.geofenceLat;
      gateLng = vehicle.geofenceLng;
      gateRadius = math.max(120, vehicle.geofenceRadius.toDouble());
      gateName = 'School';
    } else {
      for (final s in stops) {
        if (s.isParentPin) continue;
        if (_schoolNameRx.hasMatch(s.name)) {
          gateLat = s.latitude;
          gateLng = s.longitude;
          gateRadius = math.max(120, s.radiusM.toDouble());
          gateName = s.displayName;
          break;
        }
      }
    }

    double? dist;
    if (hasBus && (gateLat != 0 || gateLng != 0)) {
      dist = distCalc.as(
        LengthUnit.Meter,
        LatLng(busLat, busLng),
        LatLng(gateLat, gateLng),
      );
      if (dist <= gateRadius) {
        return SchoolGateStatus(
          state: SchoolGateState.atSchool,
          gateName: gateName,
          distanceToGateM: dist,
        );
      }
    }

    if (vehicle.isMoving) {
      return SchoolGateStatus(
        state: clock.hour >= 12
            ? SchoolGateState.afternoonTrip
            : SchoolGateState.morningTrip,
        gateName: gateName,
        distanceToGateM: dist,
      );
    }

    return SchoolGateStatus(
      state: SchoolGateState.none,
      gateName: gateName,
      distanceToGateM: dist,
    );
  }
}
