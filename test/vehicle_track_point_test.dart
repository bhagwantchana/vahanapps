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
  });
}
