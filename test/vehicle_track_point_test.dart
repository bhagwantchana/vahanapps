import 'package:fleet_monitor/models/vehicle_track_point.dart';
import 'package:flutter_test/flutter_test.dart';

/// Trip replay animates whatever tripHistory returns, in array order.
/// These rows are copied from a REAL response (PB08DS1117, 2026-08-04) —
/// PHP serialises every DB column as a string, and the endpoint now also
/// sends a `ts` epoch-ms column for the server-side despike. The model
/// must read the string shape and ignore the extra field, or the replay
/// screen renders an empty track with no error.
void main() {
  group('tripHistory rows parse into track points', () {
    test('the real wire shape: strings for every field, plus ts', () {
      final p = VehicleTrackPoint.fromJson(<String, dynamic>{
        'latitude': '31.206017',
        'longitude': '75.666286',
        'speed': '0',
        'course': '302',
        'acc': '1',
        'battery': '0',
        'created_at': '2026-08-04 06:05:40',
        'ts': '1785803737000',
      });
      expect(p.latitude, closeTo(31.206017, 1e-9));
      expect(p.longitude, closeTo(75.666286, 1e-9));
      expect(p.speed, 0);
      expect(p.course, 302);
      expect(p.createdAt, '2026-08-04 06:05:40');
      expect(p.hasPoint, isTrue);
    });

    test('numeric values (a future JSON-typed server) parse the same', () {
      final p = VehicleTrackPoint.fromJson(<String, dynamic>{
        'latitude': 31.206017,
        'longitude': 75.666286,
        'speed': 42,
        'ts': 1785803737000,
      });
      expect(p.latitude, closeTo(31.206017, 1e-9));
      expect(p.speed, 42);
      expect(p.hasPoint, isTrue);
    });

    test('a 0,0 row is not a point — the screen must skip it', () {
      final p = VehicleTrackPoint.fromJson(<String, dynamic>{
        'latitude': '0.000000',
        'longitude': '0.000000',
        'created_at': '2026-08-04 06:05:40',
      });
      expect(p.hasPoint, isFalse);
    });

    test('missing fields default instead of throwing', () {
      final p = VehicleTrackPoint.fromJson(<String, dynamic>{});
      expect(p.hasPoint, isFalse);
      expect(p.createdAt, '');
    });
  });

  group('extractBriefStops (>= 20s replay stop pins)', () {
    test('detects a 80s stationary dwell and skips brief 5s traffic pauses', () {
      final pts = <VehicleTrackPoint>[
        const VehicleTrackPoint(latitude: 31.180, longitude: 75.680, speed: 35, createdAt: '2026-12-05 08:10:00'),
        const VehicleTrackPoint(latitude: 31.188, longitude: 75.688, speed: 0, createdAt: '2026-12-05 08:14:00'),
        const VehicleTrackPoint(latitude: 31.18802, longitude: 75.68802, speed: 0, createdAt: '2026-12-05 08:15:20'),
        const VehicleTrackPoint(latitude: 31.195, longitude: 75.695, speed: 40, createdAt: '2026-12-05 08:17:00'),
        const VehicleTrackPoint(latitude: 31.19501, longitude: 75.69501, speed: 0, createdAt: '2026-12-05 08:17:05'),
        const VehicleTrackPoint(latitude: 31.205, longitude: 75.705, speed: 42, createdAt: '2026-12-05 08:19:00'),
      ];
      final pins = extractBriefStops(pts, minDwellSeconds: 20);
      expect(pins.length, 1);
      expect(pins.first.dwellSeconds, 80);
      expect(pins.first.dwellLabel, '1m 20s');
      expect(pins.first.timeRangeLabel, '08:14 - 08:15');
    });

    test('coalesces stationary drift fragments at the same parking spot and clusters nearby pins', () {
      final pts = <VehicleTrackPoint>[
        const VehicleTrackPoint(latitude: 30.9075, longitude: 75.7680, speed: 0, createdAt: '2026-12-05 21:00:00'),
        const VehicleTrackPoint(latitude: 30.90752, longitude: 75.76801, speed: 0, createdAt: '2026-12-05 21:00:35'),
        // Gap > 420s at same parked spot without moving >= 60m
        const VehicleTrackPoint(latitude: 30.90753, longitude: 75.76802, speed: 0, createdAt: '2026-12-05 21:10:00'),
        const VehicleTrackPoint(latitude: 30.90754, longitude: 75.76803, speed: 0, createdAt: '2026-12-05 21:10:30'),
      ];
      final pins = extractBriefStops(pts, minDwellSeconds: 20);
      expect(pins.length, 1);
      expect(pins.first.dwellSeconds, 65);

      // Re-visiting same spot later in the day produces separate stop pins, clustered for map display.
      final clusters = clusterBriefStops(const <BriefStopPin>[
        BriefStopPin(latitude: 30.9075, longitude: 75.7680, dwellSeconds: 30, startTime: '08:00', endTime: '08:01', pointIndex: 1),
        BriefStopPin(latitude: 30.90755, longitude: 75.76805, dwellSeconds: 45, startTime: '14:00', endTime: '14:01', pointIndex: 50),
        BriefStopPin(latitude: 30.9200, longitude: 75.7800, dwellSeconds: 25, startTime: '15:00', endTime: '15:00', pointIndex: 80),
      ]);
      expect(clusters.length, 2);
      expect(clusters.first.count, 2);
      expect(clusters.last.count, 1);
    });
  });

  group('extractTopOverspeedViolations', () {
    test('groups consecutive samples and ranks top peaks descending', () {
      final pts = <VehicleTrackPoint>[
        const VehicleTrackPoint(latitude: 30.90, longitude: 75.80, speed: 45, createdAt: '2026-12-22 08:00:00'),
        // Episode 1: peak 78 at index 2
        const VehicleTrackPoint(latitude: 30.91, longitude: 75.81, speed: 72, createdAt: '2026-12-22 08:01:00'),
        const VehicleTrackPoint(latitude: 30.92, longitude: 75.82, speed: 78, createdAt: '2026-12-22 08:01:20'),
        const VehicleTrackPoint(latitude: 30.93, longitude: 75.83, speed: 55, createdAt: '2026-12-22 08:02:00'),
        // Episode 2: peak 94 at index 5
        const VehicleTrackPoint(latitude: 30.94, longitude: 75.84, speed: 88, createdAt: '2026-12-22 08:05:00'),
        const VehicleTrackPoint(latitude: 30.95, longitude: 75.85, speed: 94, createdAt: '2026-12-22 08:05:15'),
        // Episode 3 (same continuous speed > limit, separated by > 90s gap): peak 81 at index 6
        const VehicleTrackPoint(latitude: 30.96, longitude: 75.86, speed: 81, createdAt: '2026-12-22 08:10:00'),
      ];

      final top = extractTopOverspeedViolations(
        pts,
        speedLimitKmh: 60,
        maxViolations: 2,
      );
      expect(top.length, 2);
      expect(top[0].peakSpeed, 94);
      expect(top[0].pointIndex, 5);
      expect(top[0].timeLabel, '08:05');
      expect(top[1].peakSpeed, 81);
      expect(top[1].pointIndex, 6);
    });
  });
}
