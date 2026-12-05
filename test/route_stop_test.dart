import 'package:fleet_monitor/models/route_stop_model.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';
import 'package:flutter_test/flutter_test.dart';

/// The "My Stop" payloads. CodeIgniter returns every DB column as a STRING,
/// so the parsers must survive '31.20605400' and '120' — a naive `as int`
/// here would crash the tracking screen the moment stops exist.
void main() {
  group('RouteStop parses CI string payloads', () {
    test('a real routeStops row', () {
      final s = RouteStop.fromJson(<String, dynamic>{
        'id': '5',
        'vehicle_id': '47',
        'name': 'Phagwara Road Stop',
        'latitude': '31.18811700',
        'longitude': '75.68866900',
        'seq': '5',
        'radius_m': '120',
      });
      expect(s.id, 5);
      expect(s.name, 'Phagwara Road Stop');
      expect(s.latitude, closeTo(31.188117, 1e-6));
      expect(s.radiusM, 120);
      expect(s.displayName, 'Phagwara Road Stop');
    });

    test('an unnamed mined stop falls back to coordinates', () {
      final s = RouteStop.fromJson(<String, dynamic>{
        'id': 9,
        'name': '  ',
        'latitude': 31.2222,
        'longitude': 75.6512,
      });
      expect(s.displayName, '31.2222, 75.6512');
    });
  });

  group('StopEta', () {
    test('a real answer', () {
      final e = StopEta.fromJson(<String, dynamic>{
        'eta': <String, dynamic>{
          'eta_seconds': 312,
          'eta_minutes': 5,
          'based_on_days': 4,
        },
        'reason': '',
        'bus': <String, dynamic>{'last_updated': '2026-08-14 06:40:11'},
      });
      expect(e.hasEta, isTrue);
      expect(e.etaMinutes, 5);
      expect(e.basedOnDays, 4);
    });

    test('the honest "history cannot answer" shape', () {
      // The server sends eta:null + a reason rather than inventing a number;
      // the card must read that as no-ETA, not as 0 minutes.
      final e = StopEta.fromJson(<String, dynamic>{
        'eta': null,
        'reason': 'no_history',
        'bus': <String, dynamic>{'last_updated': '2026-08-14 06:40:11'},
      });
      expect(e.hasEta, isFalse);
      expect(e.reason, 'no_history');
    });

    test('a completely empty payload does not crash', () {
      final e = StopEta.fromJson(const <String, dynamic>{});
      expect(e.hasEta, isFalse);
      expect(e.hasBusPosition, isFalse);
    });

    test('parses live bus coordinates when present', () {
      final e = StopEta.fromJson(<String, dynamic>{
        'eta': null,
        'reason': 'no_history',
        'bus': <String, dynamic>{
          'latitude': 30.9012,
          'longitude': 75.8573,
          'last_updated': '2026-09-06 07:30:00',
        },
      });
      expect(e.hasBusPosition, isTrue);
      expect(e.busLat, closeTo(30.9012, 1e-6));
      expect(e.busLng, closeTo(75.8573, 1e-6));
    });
  });

  group('RouteStop parent pin & RouteProgress', () {
    const schoolStops = <RouteStop>[
      RouteStop(id: 1, name: 'Stop A', latitude: 30.9000, longitude: 75.8500, seq: 1),
      RouteStop(id: 2, name: 'Stop B', latitude: 30.9100, longitude: 75.8500, seq: 2),
      RouteStop(id: 3, name: 'Stop C', latitude: 30.9200, longitude: 75.8500, seq: 3),
    ];

    test('identifies private parent pin vs school stop', () {
      final pin = RouteStop.fromJson(<String, dynamic>{
        'id': '99',
        'name': '  ',
        'latitude': '30.9150',
        'longitude': '75.8500',
        'source': 'parent',
        'visibility': 'private',
      });
      expect(pin.isParentPin, isTrue);
      expect(pin.displayName, 'My Home Pin');

      final school = RouteStop.fromJson(<String, dynamic>{
        'id': '1',
        'name': 'Main Gate',
        'latitude': '30.9000',
        'longitude': '75.8500',
        'source': 'manual',
        'visibility': 'school',
      });
      expect(school.isParentPin, isFalse);
    });

    test('morning pickup computes stops away ascending (1 -> 3)', () {
      final progress = RouteProgress.compute(
        stops: schoolStops,
        busLat: 30.9001,
        busLng: 75.8500,
        chosenStop: schoolStops[2], // Stop C
        now: DateTime(2026, 9, 6, 7, 30),
      );
      expect(progress.isMorning, isTrue);
      expect(progress.nearestStop?.id, 1);
      expect(progress.atNearestStop, isTrue);
      expect(progress.stopsAway, 2);
      expect(progress.passedTarget, isFalse);
    });

    test('afternoon drop reverses order (3 -> 1)', () {
      final progress = RouteProgress.compute(
        stops: schoolStops,
        busLat: 30.9201,
        busLng: 75.8500,
        chosenStop: schoolStops[0], // Stop A
        now: DateTime(2026, 9, 6, 14, 15),
      );
      expect(progress.isMorning, isFalse);
      expect(progress.nearestStop?.id, 3);
      expect(progress.stopsAway, 2);
      expect(progress.passedTarget, isFalse);
    });

    test('marks passedTarget when bus has gone past chosen stop', () {
      final progress = RouteProgress.compute(
        stops: schoolStops,
        busLat: 30.9200,
        busLng: 75.8500,
        chosenStop: schoolStops[0], // Stop A in morning
        now: DateTime(2026, 9, 6, 8, 10),
      );
      expect(progress.stopsAway, isNull);
      expect(progress.passedTarget, isTrue);
    });

    test('private pin without school stops computes straight-line distance', () {
      const pin = RouteStop(
        id: 50,
        name: 'My Home',
        latitude: 30.9100,
        longitude: 75.8500,
        source: 'parent',
        visibility: 'private',
      );
      final progress = RouteProgress.compute(
        stops: const <RouteStop>[pin],
        busLat: 30.9000,
        busLng: 75.8500,
        chosenStop: pin,
        now: DateTime(2026, 9, 6, 7, 45),
      );
      expect(progress.distanceToTargetM, isNotNull);
      expect(progress.distanceToTargetM!, greaterThan(1000));
      expect(progress.stopsAway, isNull);
    });
  });

  group('RouteStopsBundle, BusDelayBanner & StopSkipRecord', () {
    test('parses active_delay, my_skips, and skip_summary cleanly', () {
      final bundle = RouteStopsBundle.fromApiResponse(<String, dynamic>{
        'flag': 1,
        'data': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': '4',
            'name': 'Model Town',
            'latitude': '30.901',
            'longitude': '75.851',
            'seq': '2',
            'radius_m': '120',
          },
        ],
        'active_delay': <String, dynamic>{
          'id': '7',
          'delay_minutes': '20',
          'reason': 'Heavy rain near railway crossing',
          'created_at': '2026-11-28 07:45:00',
        },
        'my_skips': <Map<String, dynamic>>[
          <String, dynamic>{
            'stop_id': '4',
            'shift': 'morning',
            'student_note': 'On leave',
          },
        ],
        'skip_summary': <Map<String, dynamic>>[
          <String, dynamic>{
            'stop_id': '4',
            'shift': 'morning',
            'skip_count': '3',
          },
        ],
      });

      expect(bundle.stops.length, 1);
      expect(bundle.activeDelay, isNotNull);
      expect(bundle.activeDelay!.delayMinutes, 20);
      expect(bundle.activeDelay!.timeLabel, '07:45');
      expect(bundle.isStopSkipped(4), isTrue);
      expect(bundle.skipFor(4)?.shift, 'morning');
      expect(bundle.skipCountByStop[4], 3);
    });

    test('tolerates legacy server response without delay or skip keys', () {
      final bundle = RouteStopsBundle.fromApiResponse(<String, dynamic>{
        'flag': 1,
        'data': const <dynamic>[],
      });
      expect(bundle.stops, isEmpty);
      expect(bundle.activeDelay, isNull);
      expect(bundle.mySkips, isEmpty);
      expect(bundle.skipCountByStop, isEmpty);
    });
  });

  group('StopVisitReport', () {
    test('parses stopped visits and statuses cleanly', () {
      final rep = StopVisitReport.fromJson(<String, dynamic>{
        'date': '2026-12-05',
        'stops': <Map<String, dynamic>>[
          <String, dynamic>{
            'stop_id': '12',
            'name': 'Sarhali Stop',
            'status': 'stopped',
            'first_stop_at': '08:14',
            'total_dwell_seconds': '42',
            'visit_count': '1',
            'is_parent_pin': '1',
            'visits': <Map<String, dynamic>>[
              <String, dynamic>{
                'time': '08:14',
                'shift': 'morning',
                'dwell_seconds': '42',
              },
            ],
          },
        ],
      });
      expect(rep.date, '2026-12-05');
      expect(rep.stops.length, 1);
      expect(rep.stops.first.status, 'stopped');
      expect(rep.stops.first.isParentPin, isTrue);
      expect(rep.stops.first.visits.first.dwellSeconds, 42);
    });
  });

  group('SchoolGateStatus', () {
    test('detects atSchool when inside compound geofence', () {
      const v = VehicleRecord(
        id: 1,
        geofenceLat: 31.1884,
        geofenceLng: 75.6886,
        geofenceRadius: 200,
        speed: 0,
      );
      final gs = SchoolGateStatus.evaluate(
        vehicle: v,
        stops: const <RouteStop>[],
        busLat: 31.1885,
        busLng: 75.6886,
        now: DateTime(2026, 12, 5, 13, 30),
      );
      expect(gs.state, SchoolGateState.atSchool);
    });

    test('detects afternoonTrip when moving away in afternoon', () {
      final v = VehicleRecord(
        id: 1,
        geofenceLat: 31.1884,
        geofenceLng: 75.6886,
        geofenceRadius: 200,
        speed: 35,
        acc: 1,
        tsEpochMs: DateTime.now().millisecondsSinceEpoch,
      );
      final gs = SchoolGateStatus.evaluate(
        vehicle: v,
        stops: const <RouteStop>[],
        busLat: 31.2100,
        busLng: 75.7000,
        now: DateTime(2026, 12, 5, 14, 15),
      );
      expect(gs.state, SchoolGateState.afternoonTrip);
    });
  });
}
