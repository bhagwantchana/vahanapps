import 'package:fleet_monitor/models/model_helpers.dart';
import 'package:latlong2/latlong.dart';

class VehicleTrackPoint {
  final double latitude;
  final double longitude;
  final double speed;
  final double course;
  final String createdAt;

  const VehicleTrackPoint({
    this.latitude = 0,
    this.longitude = 0,
    this.speed = 0,
    this.course = 0,
    this.createdAt = '',
  });

  factory VehicleTrackPoint.fromJson(Map<String, dynamic> json) {
    return VehicleTrackPoint(
      latitude: toDouble(json['latitude']),
      longitude: toDouble(json['longitude']),
      speed: toDouble(json['speed']),
      course: toDouble(json['course']),
      createdAt: toStringValue(json['created_at']),
    );
  }

  bool get hasPoint => latitude != 0 || longitude != 0;

  LatLng toLatLng() => LatLng(latitude, longitude);
}

class BriefStopPin {
  const BriefStopPin({
    required this.latitude,
    required this.longitude,
    required this.dwellSeconds,
    required this.startTime,
    required this.endTime,
    required this.pointIndex,
  });

  final double latitude;
  final double longitude;
  final int dwellSeconds;
  final String startTime;
  final String endTime;
  final int pointIndex;

  LatLng get point => LatLng(latitude, longitude);

  String get dwellLabel {
    if (dwellSeconds < 60) return '${dwellSeconds}s';
    if (dwellSeconds >= 3600) {
      final h = dwellSeconds ~/ 3600;
      final m = (dwellSeconds % 3600) ~/ 60;
      return m > 0 ? '${h}h ${m}m' : '${h}h';
    }
    final m = dwellSeconds ~/ 60;
    final s = dwellSeconds % 60;
    return (m < 5 && s > 0) ? '${m}m ${s}s' : '${m}m';
  }

  String get timeRangeLabel {
    String hhmm(String raw) => raw.length >= 16 ? raw.substring(11, 16) : raw;
    final a = hhmm(startTime);
    final b = hhmm(endTime);
    if (a.isEmpty) return b;
    return a == b || b.isEmpty ? a : '$a - $b';
  }
}

/// Identifies stationary halts (>= [minDwellSeconds]) along a chronological
/// track for clickable stop markers in Replay.
List<BriefStopPin> extractBriefStops(
  List<VehicleTrackPoint> points, {
  int minDwellSeconds = 40,
  double maxSpreadMeters = 45,
}) {
  if (points.length < 2) return const <BriefStopPin>[];
  const distCalc = Distance();

  DateTime? parseTs(String s) {
    final clean = s.trim();
    if (clean.isEmpty) return null;
    return DateTime.tryParse(
      clean.contains('T') ? clean : clean.replaceFirst(' ', 'T'),
    );
  }

  final out = <BriefStopPin>[];
  var cLat = points.first.latitude;
  var cLng = points.first.longitude;
  var n = 1;
  var startIdx = 0;
  var firstTs = parseTs(points.first.createdAt);
  var lastTs = firstTs;
  var firstStr = points.first.createdAt;
  var lastStr = points.first.createdAt;

  void flush() {
    if (firstTs == null || lastTs == null) return;
    final dur = lastTs.difference(firstTs).inSeconds;
    if (dur >= minDwellSeconds && dur <= 86400) {
      out.add(
        BriefStopPin(
          latitude: cLat,
          longitude: cLng,
          dwellSeconds: dur,
          startTime: firstStr,
          endTime: lastStr,
          pointIndex: startIdx,
        ),
      );
    }
  }

  for (var i = 1; i < points.length; i++) {
    final pt = points[i];
    if (!pt.hasPoint) continue;
    final ts = parseTs(pt.createdAt);
    final gapSec = (ts != null && lastTs != null)
        ? ts.difference(lastTs).inSeconds
        : 0;
    final d = distCalc.as(
      LengthUnit.Meter,
      LatLng(cLat, cLng),
      pt.toLatLng(),
    );

    if (gapSec >= 0 && gapSec <= 420 && d <= maxSpreadMeters) {
      n++;
      cLat += (pt.latitude - cLat) / n;
      cLng += (pt.longitude - cLng) / n;
      if (ts != null) {
        lastTs = ts;
        lastStr = pt.createdAt;
      }
      continue;
    }

    flush();
    cLat = pt.latitude;
    cLng = pt.longitude;
    n = 1;
    startIdx = i;
    firstTs = ts;
    lastTs = ts;
    firstStr = pt.createdAt;
    lastStr = pt.createdAt;
  }
  flush();

  // Merge consecutive stationary fragments at the same spot when the vehicle
  // never actually drove >= 60m away between them (prevents parked GPS drift
  // from producing 10 overlapping 20-35s pins on one parking bay).
  if (out.length < 2) return out;
  final merged = <BriefStopPin>[out.first];
  for (var k = 1; k < out.length; k++) {
    final prev = merged.last;
    final cur = out[k];
    final sep = distCalc.as(LengthUnit.Meter, prev.point, cur.point);
    var leftSpot = sep > 60;
    if (!leftSpot) {
      for (var pIdx = prev.pointIndex; pIdx <= cur.pointIndex && pIdx < points.length; pIdx++) {
        if (!points[pIdx].hasPoint) continue;
        if (distCalc.as(LengthUnit.Meter, prev.point, points[pIdx].toLatLng()) > 60) {
          leftSpot = true;
          break;
        }
      }
    }
    if (!leftSpot) {
      final combinedDur = (prev.dwellSeconds + cur.dwellSeconds).clamp(0, 86400);
      merged[merged.length - 1] = BriefStopPin(
        latitude: (prev.latitude + cur.latitude) / 2,
        longitude: (prev.longitude + cur.longitude) / 2,
        dwellSeconds: combinedDur,
        startTime: prev.startTime,
        endTime: cur.endTime,
        pointIndex: prev.pointIndex,
      );
    } else {
      merged.add(cur);
    }
  }
  return merged;
}

/// Visual cluster of [BriefStopPin]s sitting within [radiusMeters] of each
/// other (for routes that revisit the same gate/intersection multiple times).
class BriefStopCluster {
  const BriefStopCluster({required this.stops});

  final List<BriefStopPin> stops;

  BriefStopPin get primary => stops.first;
  LatLng get point => primary.point;
  int get count => stops.length;
  int get totalDwellSeconds =>
      stops.fold<int>(0, (sum, s) => sum + s.dwellSeconds);
}

List<BriefStopCluster> clusterBriefStops(
  List<BriefStopPin> stops, {
  double radiusMeters = 60,
}) {
  if (stops.isEmpty) return const <BriefStopCluster>[];
  const distCalc = Distance();
  final clusters = <List<BriefStopPin>>[];

  for (final stop in stops) {
    List<BriefStopPin>? target;
    for (final c in clusters) {
      if (distCalc.as(LengthUnit.Meter, c.first.point, stop.point) <=
          radiusMeters) {
        target = c;
        break;
      }
    }
    if (target != null) {
      target.add(stop);
    } else {
      clusters.add(<BriefStopPin>[stop]);
    }
  }
  return clusters.map((c) => BriefStopCluster(stops: c)).toList();
}

/// Cap replay stop markers at [maxClusters], keeping the halts where the
/// vehicle stopped longest while preserving chronological order along the route.
List<BriefStopCluster> capBriefStopClusters(
  List<BriefStopCluster> clusters, {
  int maxClusters = 12,
}) {
  if (maxClusters <= 0 || clusters.length <= maxClusters) {
    return clusters;
  }
  final ranked = List<BriefStopCluster>.from(clusters)
    ..sort((a, b) {
      final dwellCmp = b.totalDwellSeconds.compareTo(a.totalDwellSeconds);
      if (dwellCmp != 0) return dwellCmp;
      return a.primary.pointIndex.compareTo(b.primary.pointIndex);
    });
  final top = ranked.take(maxClusters).toList()
    ..sort((a, b) => a.primary.pointIndex.compareTo(b.primary.pointIndex));
  return top;
}

/// Smart anti-clutter stop selector for map replay:
/// starts at 2 min stops and steps up the threshold (5m -> 10m -> 20m -> top 6)
/// automatically so long full-day routes stay crisp instead of drowning the map.
List<BriefStopCluster> buildSmartReplayStops(
  List<BriefStopPin> stops, {
  int maxMarkers = 6,
  double clusterRadiusMeters = 75,
}) {
  if (stops.isEmpty) return const <BriefStopCluster>[];
  for (final minSec in const <int>[120, 300, 600, 1200]) {
    final matching = stops.where((s) => s.dwellSeconds >= minSec).toList();
    if (matching.isEmpty) continue;
    final clustered = clusterBriefStops(
      matching,
      radiusMeters: clusterRadiusMeters,
    );
    if (clustered.length <= maxMarkers) {
      return clustered;
    }
  }
  final fallback = stops.where((s) => s.dwellSeconds >= 120).toList();
  final source = fallback.isNotEmpty ? fallback : stops;
  final clustered = clusterBriefStops(
    source,
    radiusMeters: clusterRadiusMeters,
  );
  return capBriefStopClusters(clustered, maxClusters: maxMarkers);
}

/// Represents a distinct overspeed episode along a track history, pointing
/// directly to the peak-speed GPS sample so the map can jump right to it.
class OverspeedViolation {
  const OverspeedViolation({
    required this.pointIndex,
    required this.point,
    required this.peakSpeed,
    required this.limitKmh,
    this.sampleCount = 1,
  });

  final int pointIndex;
  final VehicleTrackPoint point;
  final int peakSpeed;
  final int limitKmh;
  final int sampleCount;

  String get timeLabel {
    final s = point.createdAt.trim();
    return s.length >= 16 ? s.substring(11, 16) : s;
  }
}

/// Groups consecutive overspeed pings into distinct episodes and returns the
/// top [maxViolations] ranked by peak speed descending.
List<OverspeedViolation> extractTopOverspeedViolations(
  List<VehicleTrackPoint> points, {
  int? speedLimitKmh,
  int maxViolations = 5,
}) {
  if (points.isEmpty || maxViolations <= 0) return const <OverspeedViolation>[];
  final limit = (speedLimitKmh != null && speedLimitKmh > 0) ? speedLimitKmh : 60;

  DateTime? parseTs(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return null;
    return DateTime.tryParse(
      clean.contains('T') ? clean : clean.replaceFirst(' ', 'T'),
    );
  }

  final episodes = <OverspeedViolation>[];
  int? epPeakIdx;
  VehicleTrackPoint? epPeakPt;
  var epPeakSpeed = 0.0;
  var epCount = 0;
  DateTime? epLastTs;

  void flushEpisode() {
    if (epPeakIdx != null && epPeakPt != null) {
      episodes.add(
        OverspeedViolation(
          pointIndex: epPeakIdx!,
          point: epPeakPt!,
          peakSpeed: epPeakSpeed.round(),
          limitKmh: limit,
          sampleCount: epCount,
        ),
      );
    }
    epPeakIdx = null;
    epPeakPt = null;
    epPeakSpeed = 0.0;
    epCount = 0;
    epLastTs = null;
  }

  for (var i = 0; i < points.length; i++) {
    final p = points[i];
    if (!p.hasPoint || p.speed <= limit) {
      flushEpisode();
      continue;
    }
    final ts = parseTs(p.createdAt);
    final gapTooLong =
        ts != null && epLastTs != null && ts.difference(epLastTs!).inSeconds > 90;
    if (gapTooLong) {
      flushEpisode();
    }
    if (epPeakIdx == null || p.speed > epPeakSpeed) {
      epPeakIdx = i;
      epPeakPt = p;
      epPeakSpeed = p.speed;
    }
    epCount++;
    epLastTs = ts;
  }
  flushEpisode();

  episodes.sort((a, b) {
    final spd = b.peakSpeed.compareTo(a.peakSpeed);
    if (spd != 0) return spd;
    return a.pointIndex.compareTo(b.pointIndex);
  });
  return episodes.take(maxViolations).toList(growable: false);
}
