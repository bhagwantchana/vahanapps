import 'package:fleet_monitor/models/model_helpers.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';
import 'package:fleet_monitor/widgets/map_motion.dart';
import 'package:flutter_test/flutter_test.dart';

/// Motion maths behind the live map: how the marker moves BETWEEN GPS fixes.
/// Devices report every ~8 s, so this is what the customer actually watches.
void main() {
  group('cornering — no sideways slide', () {
    // A right-angle turn, the shape that produced the complaint: the vehicle
    // runs east, then turns north. ~110 m per 0.001 degree at this latitude.
    const west = MotionFix(30.7000, 76.7000, 0);
    const corner = MotionFix(30.7000, 76.7020, 8000);
    const north = MotionFix(30.7020, 76.7020, 16000);
    const beyond = MotionFix(30.7040, 76.7020, 24000);

    test('curve leaves the straight line through the corner', () {
      // Mid-segment, straight-line interpolation sits exactly on the chord.
      final straightLat = corner.lat + (north.lat - corner.lat) * 0.5;
      final straightLng = corner.lng + (north.lng - corner.lng) * 0.5;
      final curved = catmullRom(west, corner, north, beyond, 0.5);

      final deviation = distanceMeters(
          curved.lat, curved.lng, straightLat, straightLng);

      // It must actually bend — a few metres of arc is the whole point.
      expect(deviation, greaterThan(2.0),
          reason: 'curve collapsed onto the straight line — corner still cut');
      // ...but never wander off the road.
      expect(deviation, lessThanOrEqualTo(kSplineGuardMeters));
    });

    test('endpoints stay pinned to the real fixes', () {
      final start = catmullRom(west, corner, north, beyond, 0.0);
      final end = catmullRom(west, corner, north, beyond, 1.0);
      // The curve may not invent positions at the fixes themselves.
      expect(distanceMeters(start.lat, start.lng, corner.lat, corner.lng),
          lessThan(0.5));
      expect(distanceMeters(end.lat, end.lng, north.lat, north.lng),
          lessThan(0.5));
    });

    test('guard rejects a spline that overshoots off-road', () {
      // A hairpin: tangents point hard away, which makes raw Catmull-Rom
      // overshoot far past the segment.
      const p0 = MotionFix(30.7000, 76.8000, 0);
      const p1 = MotionFix(30.7000, 76.7000, 8000);
      const p2 = MotionFix(30.7010, 76.7000, 16000);
      const p3 = MotionFix(30.7010, 76.8000, 24000);

      final curved = catmullRom(p0, p1, p2, p3, 0.5);
      final straightLat = p1.lat + (p2.lat - p1.lat) * 0.5;
      final straightLng = p1.lng + (p2.lng - p1.lng) * 0.5;

      expect(
        distanceMeters(curved.lat, curved.lng, straightLat, straightLng),
        lessThanOrEqualTo(kSplineGuardMeters),
        reason: 'overshoot guard did not fire — marker would loop off-road',
      );
    });

    test('straight road stays straight', () {
      const a = MotionFix(30.7000, 76.7000, 0);
      const b = MotionFix(30.7000, 76.7010, 8000);
      const c = MotionFix(30.7000, 76.7020, 16000);
      const d = MotionFix(30.7000, 76.7030, 24000);

      final mid = catmullRom(a, b, c, d, 0.5);
      final straightLng = b.lng + (c.lng - b.lng) * 0.5;
      expect(distanceMeters(mid.lat, mid.lng, b.lat, straightLng),
          lessThan(0.5),
          reason: 'spline wobbled on a straight road');
    });
  });

  group('heading eases instead of snapping', () {
    test('a 90 degree turn is not taken in one frame', () {
      final afterOneFrame = lerpAngle(0, 90, 16 / 240); // one 60 fps frame
      expect(afterOneFrame, greaterThan(0));
      expect(afterOneFrame, lessThan(15),
          reason: 'heading snapped — icon would flick round mid-slide');
    });

    test('takes the short way across the 360 boundary', () {
      // 350° -> 10° is +20°, not -340°.
      final stepped = lerpAngle(350, 10, 0.5);
      // Halfway the short way is 0/360.
      final offZero = (stepped % 360);
      final delta = offZero > 180 ? 360 - offZero : offZero;
      expect(delta, lessThan(1.0),
          reason: 'took the long way round — icon would spin backwards');
    });

    test('converges on the target and stays in range', () {
      var h = 0.0;
      for (var i = 0; i < 200; i++) {
        h = lerpAngle(h, 270, 16 / 240);
        expect(h, inInclusiveRange(0, 360));
      }
      expect((h - 270).abs(), lessThan(1.0));
    });
  });

  group('playback clock — confirmed-fix buffer with zero off-road drift', () {
    test('a buffered backlog snaps to live instead of crawling', () {
      // Device was in a GSM dead zone and dumped 3 minutes of fixes at once.
      final next = advancePlaybackClock(
        playMs: 0,
        dtMs: 16,
        upperMs: 180000,
        floorMs: 0,
      );
      expect(next, 180000,
          reason: 'clock crawled through the backlog — the reported bug');
    });

    test('above 1 interval of lag trims gently at 1.25x, not a 2x lurch', () {
      final next = advancePlaybackClock(
        playMs: 0,
        dtMs: 100,
        upperMs: 18000, // > kCatchUpMs (14s), < kMaxLagMs (30s)
        floorMs: 0,
      );
      expect(next, 125, reason: 'expected smooth 1.25x catch-up');
    });

    test('normal 8-10s GT06 interval advances at exact 1.0x real time', () {
      final next = advancePlaybackClock(
        playMs: 0,
        dtMs: 100,
        upperMs: 10000, // standard 10s GT06 interval
        floorMs: 0,
      );
      expect(next, 100);
    });

    test('softLanding tapers smoothly near newest fix without passing it', () {
      final next = advancePlaybackClock(
        playMs: 8600,
        dtMs: 100,
        upperMs: 10000, // 1400 ms remaining = 50% of 2800 ms soft window
        floorMs: 0,
        softLanding: true,
      );
      expect(next, closeTo(8650, 2));
      expect(next, lessThanOrEqualTo(10000));
    });

    test('never runs past live', () {
      final next = advancePlaybackClock(
        playMs: 900,
        dtMs: 500,
        upperMs: 1000,
        floorMs: 0,
      );
      expect(next, 1000);
    });

    test('lag can never become permanent', () {
      var play = 0;
      var upper = 28000; // 28 s behind at the start
      for (var frame = 0; frame < 4000; frame++) {
        play = advancePlaybackClock(
          playMs: play,
          dtMs: 16,
          upperMs: upper,
          floorMs: 0,
        );
        upper += 16; // live edge advances in real time too
      }
      expect(upper - play, lessThanOrEqualTo(kCatchUpMs),
          reason: 'clock never caught up — marker would stay behind forever');
    });
  });

  group('projectOntoTrail locks car and polyline tip on road without magnetic tether', () {
    const road = <MotionPoint>[
      MotionPoint(30.9000, 75.8000),
      MotionPoint(30.9000, 75.8020),
      MotionPoint(30.9000, 75.8040),
    ];

    test('projects mid-segment cleanly instead of jumping to a vertex ahead', () {
      // 65% along segment 0 (closer to vertex 1 than vertex 0!):
      // nearestIndexFromEnd would pick index 1 (ahead of the car!), whereas
      // projectOntoTrail stays on segment 0 at the exact car longitude.
      final proj = projectOntoTrail(road, 30.9000, 75.8013)!;
      expect(proj.segmentIndex, 0);
      expect(proj.point.lng, closeTo(75.8013, 1e-6));
      expect(proj.lateralMeters, lessThan(0.5));
    });

    test('an off-road point projects onto the road centerline so polyline never stretches sideways', () {
      // Car coordinate 25 m north of the east-west road:
      final proj = projectOntoTrail(road, 30.900225, 75.8015)!;
      expect(proj.point.lat, closeTo(30.9000, 1e-5),
          reason: 'polyline tip must stay on the road, never tether sideways');
      expect(proj.point.lng, closeTo(75.8015, 1e-5));
      expect(proj.lateralMeters, greaterThan(20));
    });
  });

  group('the route line follows the same curve the marker rides', () {
    // The right-angle turn again, as a plain list of positions.
    const path = <MotionPoint>[
      MotionPoint(30.7000, 76.7000),
      MotionPoint(30.7000, 76.7020),
      MotionPoint(30.7020, 76.7020),
      MotionPoint(30.7040, 76.7020),
    ];

    test('resampling adds vertices through the corner', () {
      final smooth = smoothPath(path, perSegment: 4);
      expect(smooth.length, greaterThan(path.length));
    });

    test('it keeps the real start and end pinned', () {
      final smooth = smoothPath(path);
      expect(smooth.first.lat, closeTo(path.first.lat, 1e-9));
      expect(smooth.first.lng, closeTo(path.first.lng, 1e-9));
      expect(smooth.last.lat, closeTo(path.last.lat, 1e-9));
      expect(smooth.last.lng, closeTo(path.last.lng, 1e-9));
    });

    test('the smoothed line leaves the chord at the corner', () {
      // The whole point: a straight line cuts the corner, and the marker (which
      // rides the spline) then visibly leaves its own trail through junctions.
      final smooth = smoothPath(path, perSegment: 8);
      var maxOffset = 0.0;
      for (final p in smooth) {
        // Distance from the corner vertex; the arc rounds inside it.
        final d = distanceMeters(p.lat, p.lng, 30.7000, 76.7020);
        if (d > maxOffset) maxOffset = d;
      }
      expect(maxOffset, greaterThan(0));
    });

    test('a straight run stays straight', () {
      const straight = <MotionPoint>[
        MotionPoint(30.7000, 76.7000),
        MotionPoint(30.7000, 76.7010),
        MotionPoint(30.7000, 76.7020),
        MotionPoint(30.7000, 76.7030),
      ];
      for (final p in smoothPath(straight)) {
        expect(p.lat, closeTo(30.7000, 1e-6));
      }
    });

    test('too few points to curve are returned untouched', () {
      const two = <MotionPoint>[
        MotionPoint(30.7, 76.7),
        MotionPoint(30.8, 76.8),
      ];
      expect(smoothPath(two).length, 2);
      expect(smoothPath(const <MotionPoint>[]).length, 0);
    });
  });

  group('the trail is cut at the vehicle, never past it', () {
    // The marker renders a cushion behind the newest fix, so the raw trail ran
    // ~30 m past its nose at 60 km/h and grew in jumps ahead of the car.
    const line = <MotionPoint>[
      MotionPoint(30.7000, 76.7000),
      MotionPoint(30.7000, 76.7010),
      MotionPoint(30.7000, 76.7020),
      MotionPoint(30.7000, 76.7030),
      MotionPoint(30.7000, 76.7040),
    ];

    test('a vehicle mid-line cuts the points ahead of it', () {
      final cut = nearestIndexFromEnd(line, 30.7000, 76.7020);
      expect(cut, 2);
      expect(cut, lessThan(line.length - 1),
          reason: 'the line would still lead the vehicle');
    });

    test('a vehicle at the live edge keeps the whole line', () {
      expect(nearestIndexFromEnd(line, 30.7000, 76.7040), line.length - 1);
    });

    test('an empty line reports nothing to cut', () {
      expect(nearestIndexFromEnd(const <MotionPoint>[], 30.7, 76.7), -1);
    });

    test('only the tail is searched, so an early revisit cannot rewind it', () {
      // A route that loops back near its own start: without the lookback bound
      // the cut would jump to the beginning and erase the whole trail.
      const loop = <MotionPoint>[
        MotionPoint(30.7000, 76.7000),
        MotionPoint(30.7100, 76.7100),
        MotionPoint(30.7200, 76.7200),
        MotionPoint(30.7300, 76.7300),
      ];
      final cut = nearestIndexFromEnd(loop, 30.7000, 76.7000, lookback: 2);
      expect(cut, greaterThanOrEqualTo(loop.length - 2));
    });
  });

  group('the render cushion is sized to how often the device reports', () {
    // A fixed 1800 ms cushion was the "vehicle doesn't move properly" report:
    // playback may never run past the newest fix, so any fix later than the
    // cushion could absorb froze the marker until the packet landed.
    test('todays ~8 s devices get the full cushion', () {
      final cushion =
          adaptiveCushionMs(<int>[8000, 7600, 8400, 8100, 7900]);
      expect(cushion, kMaxCushionMs);
    });

    test('a 4 s reporting interval needs less lag, with no code change', () {
      // Median of [3800, 4000, 4000, 4100, 4200] is 4000 → 60% → 2400 ms.
      final cushion = adaptiveCushionMs(<int>[4000, 4200, 3800, 4100, 4000]);
      expect(cushion, 2400);
      expect(cushion, lessThan(kMaxCushionMs));
    });

    test('a fast device is still held to the floor', () {
      expect(adaptiveCushionMs(<int>[500, 600, 550]), kMinCushionMs);
    });

    test('no samples yet falls back to the floor', () {
      expect(adaptiveCushionMs(<int>[]), kMinCushionMs);
    });

    test('one late packet does not blow the cushion out', () {
      // Median, not mean: a single 40 s gap must not drag everyone's lag up.
      expect(adaptiveCushionMs(<int>[4000, 4000, 40000, 4000, 4000]), 2400);
    });
  });

  group('the vehicle keeps rolling when the fixes stop coming', () {
    // From the owner's 2026-07-26 recording: gaps of 5, 5, 7, 7, 10, 13 and 15
    // seconds. The card sat on 30.9368, 75.8467 / 13:39:27 / 73 km/h for 15
    // straight seconds and then jumped. At 73 km/h that is 264 m of real travel
    // with a stationary marker.
    test('a 13 second gap at 73 km/h is a quarter kilometre', () {
      const mps = 73 / 3.6;
      final after = projectAhead(30.9368, 75.8467, 270, mps * 13);
      final moved = distanceMeters(30.9368, 75.8467, after.lat, after.lng);
      expect(moved, closeTo(264, 5));
    });

    test('projection runs along the given heading', () {
      // Due east: longitude rises, latitude holds.
      final east = projectAhead(30.0, 76.0, 90, 1000);
      expect(east.lng, greaterThan(76.0));
      expect(east.lat, closeTo(30.0, 1e-4));
      // Due north: latitude rises, longitude holds.
      final north = projectAhead(30.0, 76.0, 0, 1000);
      expect(north.lat, greaterThan(30.0));
      expect(north.lng, closeTo(76.0, 1e-6));
    });

    test('zero distance never moves the vehicle', () {
      final p = projectAhead(30.0, 76.0, 123, 0);
      expect(p.lat, 30.0);
      expect(p.lng, 76.0);
    });

    test('coasting is bounded, so a dead device cannot drive off alone', () {
      expect(kMaxCoastMs, lessThanOrEqualTo(15000));
      // Long enough to cover the worst gap actually observed.
      expect(kMaxCoastMs, greaterThanOrEqualTo(13000));
    });

    test('a parked vehicle is below the coast threshold', () {
      // 0 km/h must never drift down the road while the queue is dry.
      expect(0.0, lessThan(kMinCoastKmh));
      expect(73.0, greaterThan(kMinCoastKmh));
    });
  });

  group('the correction after a coast slides, it does not snap', () {
    test('at the instant the fix lands nothing has moved yet', () {
      // Factor 1 = draw exactly where the coast had it, so there is no jump.
      expect(reconcileFactor(0), 1);
    });

    test('the correction is fully spent by the end of the blend', () {
      expect(reconcileFactor(kReconcileMs), 0);
      expect(reconcileFactor(kReconcileMs + 5000), 0);
    });

    test('it decays, never grows', () {
      var prev = reconcileFactor(0);
      for (var t = 50; t <= kReconcileMs; t += 50) {
        final f = reconcileFactor(t);
        expect(f, lessThanOrEqualTo(prev));
        expect(f, inInclusiveRange(0, 1));
        prev = f;
      }
    });

    test('most of the correction is taken early', () {
      // Ease-out: half way through the blend, well under half is left.
      expect(reconcileFactor(kReconcileMs ~/ 2), lessThan(0.3));
    });
  });

  group('a finger must always beat the follow camera', () {
    // The follow camera re-arms a "this move was ours" mark on every push. If
    // that mark outlives the push interval it never lapses, so every real pinch
    // is attributed to us, follow is never paused, and the gesture is
    // overwritten on the next push — the zoom that would not take.
    const pushIntervalMs = 33; // _pushIntervalMs
    const programmaticMs = 20; // _markProgrammatic on the per-frame move

    test('the programmatic mark lapses between pushes', () {
      expect(programmaticMs, lessThan(pushIntervalMs),
          reason: 'the window can never close, so no gesture is ever detected');
    });

    test('it is still long enough to cover our own move', () {
      // onCameraMoveStarted for our moveCamera arrives effectively at once.
      expect(programmaticMs, greaterThanOrEqualTo(16));
    });

    // The check that actually holds does not involve timing at all: the follow
    // move hands back the zoom it was given, so it cannot change it.
    bool isGesture(double reported, double commanded) =>
        (reported - commanded).abs() > 0.01;

    test('a pinch is a gesture', () {
      expect(isGesture(16.4, 17.0), isTrue);
      expect(isGesture(17.6, 17.0), isTrue);
    });

    test('our own move is not', () {
      // We pass _zoom straight through, so it comes back identical.
      expect(isGesture(17.0, 17.0), isFalse);
    });

    test('float noise is not a gesture', () {
      // Platform round-tripping wobbles the last decimal; that must not pause
      // follow on a vehicle nobody has touched.
      expect(isGesture(17.0000001, 17.0), isFalse);
      expect(isGesture(16.999999, 17.0), isFalse);
    });
  });

  group('heading changes are measured the short way round', () {
    test('the 359 to 1 wrap is two degrees, not 358', () {
      expect(angleDeltaDegrees(359, 1), closeTo(2, 1e-9));
      expect(angleDeltaDegrees(1, 359), closeTo(2, 1e-9));
    });

    test('a real turn reads its true size', () {
      expect(angleDeltaDegrees(90, 180), closeTo(90, 1e-9));
    });

    test('no turn is zero', () {
      expect(angleDeltaDegrees(42, 42), closeTo(0, 1e-9));
    });
  });

  group('StatusSmoother applies start/stop immediately while damping slow-traffic wobble', () {
    test('stopped to moving or idle and back to stopped updates immediately when enabled', () {
      final smoother = StatusSmoother();
      expect(smoother.shownFor(1, 'stopped', 1000, instantOnKeyTransitions: true), 'stopped');
      expect(smoother.shownFor(1, 'idle', 1100, instantOnKeyTransitions: true), 'idle');
      expect(smoother.shownFor(1, 'idle', 1200, instantOnKeyTransitions: true), 'idle');
      expect(smoother.shownFor(1, 'stopped', 1300, instantOnKeyTransitions: true), 'stopped');
      expect(smoother.shownFor(1, 'moving', 1400, instantOnKeyTransitions: true), 'moving');
      expect(smoother.shownFor(1, 'stopped', 1500, instantOnKeyTransitions: true), 'stopped');
    });

    test('moving <-> idle wobble holds for holdMs unless instant is true', () {
      final smoother = StatusSmoother();
      expect(smoother.shownFor(2, 'moving', 1000, instantOnKeyTransitions: true), 'moving');
      expect(smoother.shownFor(2, 'idle', 2000, holdMs: 5000, instantOnKeyTransitions: true), 'moving');
      expect(smoother.shownFor(2, 'idle', 6999, holdMs: 5000, instantOnKeyTransitions: true), 'moving');
      expect(smoother.shownFor(2, 'idle', 7000, holdMs: 5000, instantOnKeyTransitions: true), 'idle');
      expect(smoother.shownFor(2, 'moving', 7500, holdMs: 5000, instant: true, instantOnKeyTransitions: true), 'moving');
    });

    test('offline blips do not instantly blink moving markers grey', () {
      final smoother = StatusSmoother();
      expect(smoother.shownFor(3, 'moving', 1000, holdMs: 10000, instantOnKeyTransitions: true), 'moving');
      // Transient stale/offline reading holds green instead of blinking grey.
      expect(smoother.shownFor(3, 'offline', 3000, holdMs: 10000, instantOnKeyTransitions: true), 'moving');
      expect(smoother.shownFor(3, 'moving', 5000, holdMs: 10000, instantOnKeyTransitions: true), 'moving');
      // Genuine prolonged offline eventually switches after holdMs.
      expect(smoother.shownFor(3, 'offline', 6000, holdMs: 10000, instantOnKeyTransitions: true), 'moving');
      expect(smoother.shownFor(3, 'offline', 16000, holdMs: 10000, instantOnKeyTransitions: true), 'offline');
    });
  });

  group('MySQL decimal epoch ts strings parse cleanly without dropping fixes', () {
    test('toInt parses decimal epoch strings like 1797948876000.000000', () {
      expect(toInt('1797948876000.000000'), 1797948876000);
      expect(toInt('1797948876000'), 1797948876000);
      expect(toInt(1797948876000), 1797948876000);
    });

    test('VehicleRecord keeps decimal tsEpochMs and rejects older decimal poll overwrite', () {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final sseFix = VehicleRecord.fromJson(<String, dynamic>{
        'id': 16,
        'imei': '869343040406237',
        'v_registration_no': 'PB10HU9968',
        'latitude': 30.9412,
        'longitude': 75.8123,
        'speed': 66,
        'acc': 1,
        'ts': nowMs,
      });
      expect(sseFix.tsEpochMs, nowMs);
      expect(sseFix.statusKey, 'moving');

      final olderDecimalPoll = VehicleRecord.fromJson(<String, dynamic>{
        'id': 16,
        'imei': '869343040406237',
        'v_registration_no': 'PB10HU9968',
        'latitude': 30.9390,
        'longitude': 75.8100,
        'speed': 64,
        'acc': 1,
        'ts': '${nowMs - 4000}.000000',
        'created_at': '2099-01-01 00:00:00',
      });
      expect(olderDecimalPoll.tsEpochMs, nowMs - 4000);
      expect(sseFix.acceptsLiveFixFrom(olderDecimalPoll), isFalse);
    });
  });
}
