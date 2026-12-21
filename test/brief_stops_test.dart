import 'package:fleet_monitor/models/vehicle_track_point.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  VehicleTrackPoint pt(double lat, double lng, String ts) => VehicleTrackPoint(
        latitude: lat,
        longitude: lng,
        speed: 0,
        createdAt: ts,
      );

  group('extractBriefStops', () {
    test('defaults to 40s minimum dwell so short traffic pauses are ignored', () {
      final points = <VehicleTrackPoint>[
        pt(30.9000, 75.8500, '2026-12-06 08:00:00'),
        pt(30.9000, 75.8500, '2026-12-06 08:00:25'), // 25s -> ignored
        pt(30.9100, 75.8600, '2026-12-06 08:02:00'),
        pt(30.9100, 75.8600, '2026-12-06 08:02:45'), // 45s -> kept
      ];
      final stops = extractBriefStops(points);
      expect(stops.length, 1);
      expect(stops.first.dwellSeconds, 45);
    });
  });

  group('capBriefStopClusters', () {
    test('keeps longest-dwell clusters up to maxClusters in chronological order', () {
      BriefStopCluster makeCluster(int idx, int dwellSec) => BriefStopCluster(
            stops: <BriefStopPin>[
              BriefStopPin(
                latitude: 30.9 + idx * 0.01,
                longitude: 75.8,
                dwellSeconds: dwellSec,
                startTime: '2026-12-06 08:00:00',
                endTime: '2026-12-06 08:02:00',
                pointIndex: idx,
              ),
            ],
          );

      final clusters = <BriefStopCluster>[
        for (var i = 0; i < 16; i++)
          makeCluster(i, i.isEven ? 60 + i : 300 + i),
      ];

      final capped = capBriefStopClusters(clusters, maxClusters: 12);
      expect(capped.length, 12);
      // Should be sorted strictly chronologically by pointIndex
      for (var i = 1; i < capped.length; i++) {
        expect(
          capped[i].primary.pointIndex > capped[i - 1].primary.pointIndex,
          isTrue,
        );
      }
      // Every long (>=300s) halt must be retained over short 60s pauses
      final longCount = capped.where((c) => c.totalDwellSeconds >= 300).length;
      expect(longCount, 8);
    });
  });

  group('buildSmartReplayStops & dwellLabel', () {
    test('formats hour+ durations cleanly and keeps long stops up to 24h', () {
      const p1 = BriefStopPin(
        latitude: 30.9,
        longitude: 75.8,
        dwellSeconds: 5100, // 1h 25m
        startTime: '2026-12-06 08:00:00',
        endTime: '2026-12-06 09:25:00',
        pointIndex: 0,
      );
      expect(p1.dwellLabel, '1h 25m');

      final pts = <VehicleTrackPoint>[
        for (var m = 0; m <= 85; m += 5)
          pt(
            30.9000,
            75.8500,
            '2026-12-06 ${(8 + m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}:00',
          ),
      ];
      final stops = extractBriefStops(pts, minDwellSeconds: 120);
      expect(stops.length, 1);
      expect(stops.first.dwellLabel, '1h 25m');
    });

    test('automatically filters busy full-day stops to <= 6 key halts', () {
      final many = <BriefStopPin>[
        for (var i = 0; i < 10; i++)
          BriefStopPin(
            latitude: 30.8 + i * 0.01,
            longitude: 75.8,
            dwellSeconds: i < 4 ? 1800 : 180, // four 30m stops, six 3m stops
            startTime: '2026-12-06 08:00:00',
            endTime: '2026-12-06 08:30:00',
            pointIndex: i * 10,
          ),
      ];
      final smart = buildSmartReplayStops(many, maxMarkers: 6);
      expect(smart.length, 4);
      expect(smart.every((c) => c.totalDwellSeconds >= 1800), isTrue);
    });
  });
}
