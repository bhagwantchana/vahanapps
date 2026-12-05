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
    final m = dwellSeconds ~/ 60;
    final s = dwellSeconds % 60;
    return s > 0 ? '${m}m ${s}s' : '${m}m';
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
  int minDwellSeconds = 20,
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
    if (dur >= minDwellSeconds && dur <= 3600) {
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
  return out;
}
