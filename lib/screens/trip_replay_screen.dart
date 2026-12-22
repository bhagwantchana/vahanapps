import 'dart:async';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:fleet_monitor/constant/app_theme.dart';
import 'package:fleet_monitor/cubits/vehicles_cubit/vehicle_cubit.dart';
import 'package:fleet_monitor/cubits/vehicles_cubit/vehicle_state.dart';
import 'package:fleet_monitor/l10n/app_strings.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';
import 'package:fleet_monitor/models/vehicle_track_point.dart';
import 'package:fleet_monitor/repositorys/single_track_repository.dart';
import 'package:fleet_monitor/widgets/live_address_text.dart';
import 'package:fleet_monitor/widgets/map_motion.dart';
import 'package:fleet_monitor/widgets/marker_placeholder.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:lucide_icons/lucide_icons.dart';

/// Pro-level animated Trip / Today Path replay on Google Maps:
/// speed-coloured route trail, smooth interpolated vehicle marker with actual
/// map icon & heading easing, live speed/time/distance HUD, and smartly capped
/// long-stop markers with automatic non-intrusive stop popups during playback.
class TripReplayScreen extends StatefulWidget {
  const TripReplayScreen({
    super.key,
    this.initialVehicle,
    this.initialFrom,
    this.initialTo,
    this.autoPlay = false,
  });

  final VehicleRecord? initialVehicle;
  final DateTime? initialFrom;
  final DateTime? initialTo;
  final bool autoPlay;

  @override
  State<TripReplayScreen> createState() => _TripReplayScreenState();
}

class _TripReplayScreenState extends State<TripReplayScreen>
    with SingleTickerProviderStateMixin {
  final SingleTrackRepository _repo = SingleTrackRepository();
  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 8),
    ),
  );

  GoogleMapController? _mapController;
  double _dpr = 2.5;
  bool _programmaticMove = false;
  bool _followCar = true;
  bool _satellite = false;

  VehicleRecord? _vehicle;
  List<VehicleTrackPoint> _points = <VehicleTrackPoint>[];
  List<double> _cumKm = const <double>[];
  List<BriefStopPin> _briefStops = const <BriefStopPin>[];
  List<BriefStopCluster> _stopClusters = const <BriefStopCluster>[];
  List<OverspeedViolation> _topOverspeeds = const <OverspeedViolation>[];
  OverspeedViolation? _selectedOverspeed;

  // User-selected stop (stays pinned until closed) vs transient stop callout
  // popped automatically while animating past a major halt.
  BriefStopCluster? _selectedCluster;
  int _selectedClusterStopIndex = 0;
  BriefStopCluster? _autoPopupCluster;

  bool _loading = false;
  String _error = '';

  int _currentIndex = 0;
  int _lastPolylineIndex = -1;
  bool _playing = false;
  double _speedMultiplier = 1;
  double _displayedBearing = 0;

  late final AnimationController _animController;
  late DateTime _from;
  late DateTime _to;

  BitmapDescriptor? _vehicleBitmap;
  BitmapDescriptor? _startBitmap;
  BitmapDescriptor? _endBitmap;
  final Map<String, BitmapDescriptor> _stopBitmaps = <String, BitmapDescriptor>{};
  Set<Polyline> _polylines = <Polyline>{};
  Set<Marker> _staticMarkers = <Marker>{};

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: _segmentDuration,
    )
      ..addListener(_onAnimTick)
      ..addStatusListener(_onAnimStatus);

    final now = DateTime.now();
    _from = widget.initialFrom ?? DateTime(now.year, now.month, now.day);
    _to = widget.initialTo ?? now;

    _vehicle = widget.initialVehicle;
    if (_vehicle != null) {
      unawaited(_prepareBitmaps());
      unawaited(_loadTrail());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.5, 3.5);
  }

  @override
  void dispose() {
    _animController
      ..removeListener(_onAnimTick)
      ..removeStatusListener(_onAnimStatus)
      ..dispose();
    _dio.close();
    super.dispose();
  }

  Duration get _segmentDuration =>
      Duration(milliseconds: (360 / _speedMultiplier).round().clamp(35, 500));

  Future<void> _prepareBitmaps() async {
    final vehicle = _vehicle;
    if (vehicle == null) return;
    await Future.wait(<Future<void>>[
      _loadVehicleBitmap(vehicle),
      _loadEndpointBitmaps(),
    ]);
    await _loadStopBitmaps();
    if (mounted) {
      _rebuildStaticMarkers();
      setState(() {});
    }
  }

  Future<void> _loadVehicleBitmap(VehicleRecord vehicle) async {
    Uint8List? raw;
    for (final url in <String>[vehicle.statusIconUrl, vehicle.vehicleIconUrl]) {
      if (url.isEmpty) continue;
      try {
        final resp = await _dio.get<List<int>>(
          url,
          options: Options(responseType: ResponseType.bytes),
        );
        if (resp.data != null && resp.data!.isNotEmpty) {
          raw = Uint8List.fromList(resp.data!);
          break;
        }
      } catch (_) {}
    }
    raw ??= await buildPlaceholderVehiclePng(color: AppTheme.primaryBlue);

    try {
      final iconPx = (52 * _dpr).round();
      final canvasPx = (74 * _dpr).round();
      final codec = await ui.instantiateImageCodec(raw);
      final frame = await codec.getNextFrame();
      final image = frame.image;

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final size = canvasPx.toDouble();
      final center = Offset(size / 2, size / 2);

      canvas.drawCircle(
        Offset(center.dx, center.dy + 2 * _dpr),
        (iconPx / 2) * 0.72,
        Paint()
          ..color = AppTheme.primaryBlue.withValues(alpha: 0.38)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 4.5 * _dpr),
      );

      final srcW = image.width.toDouble();
      final srcH = image.height.toDouble();
      final longest = srcW > srcH ? srcW : srcH;
      final scale = longest > 0 ? (iconPx / longest) : 1.0;
      canvas.drawImageRect(
        image,
        Rect.fromLTWH(0, 0, srcW, srcH),
        Rect.fromCenter(
          center: center,
          width: srcW * scale,
          height: srcH * scale,
        ),
        Paint()..filterQuality = FilterQuality.high,
      );

      final picture = recorder.endRecording();
      final rendered = await picture.toImage(canvasPx, canvasPx);
      final bytes = await rendered.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      rendered.dispose();
      if (bytes != null && mounted) {
        _vehicleBitmap = BitmapDescriptor.bytes(
          bytes.buffer.asUint8List(),
          imagePixelRatio: _dpr,
        );
      }
    } catch (_) {}
  }

  Future<void> _loadEndpointBitmaps() async {
    Future<BitmapDescriptor?> buildDot(String letter, Color bg) async {
      final side = (28 * _dpr).round();
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final c = Offset(side / 2, side / 2);
      canvas.drawCircle(
        Offset(c.dx, c.dy + 1.5 * _dpr),
        11 * _dpr,
        Paint()
          ..color = Colors.black.withValues(alpha: 0.22)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 2 * _dpr),
      );
      canvas.drawCircle(c, 11 * _dpr, Paint()..color = bg);
      canvas.drawCircle(
        c,
        11 * _dpr,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 * _dpr,
      );
      final pb = ui.ParagraphBuilder(
        ui.ParagraphStyle(
          fontSize: 11 * _dpr,
          fontWeight: FontWeight.w900,
          textAlign: TextAlign.center,
        ),
      )
        ..pushStyle(ui.TextStyle(color: Colors.white))
        ..addText(letter);
      final para = pb.build()..layout(ui.ParagraphConstraints(width: side.toDouble()));
      canvas.drawParagraph(para, Offset(0, c.dy - para.height / 2));
      final img = await recorder.endRecording().toImage(side, side);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      if (bytes == null) return null;
      return BitmapDescriptor.bytes(bytes.buffer.asUint8List(), imagePixelRatio: _dpr);
    }

    _startBitmap ??= await buildDot('S', const Color(0xFF16A34A));
    _endBitmap ??= await buildDot('E', const Color(0xFFEF4444));
  }

  Future<BitmapDescriptor> _composeStopPillBitmap(
    String text, {
    required bool selected,
  }) async {
    final fontSize = 10.5 * _dpr;
    final padH = 8.0 * _dpr;
    final padV = 4.5 * _dpr;
    final tailH = 5.0 * _dpr;
    final iconW = 9.0 * _dpr;
    final iconGap = 4.0 * _dpr;

    final pb = ui.ParagraphBuilder(
      ui.ParagraphStyle(
        fontSize: fontSize,
        fontWeight: FontWeight.w800,
      ),
    )
      ..pushStyle(ui.TextStyle(color: Colors.white))
      ..addText(text);
    final para = pb.build()..layout(const ui.ParagraphConstraints(width: 400));
    final textW = para.maxIntrinsicWidth;
    final textH = para.height;
    para.layout(ui.ParagraphConstraints(width: textW.ceilToDouble()));

    final pillW = iconW + iconGap + textW + padH * 2;
    final pillH = textH + padV * 2;
    final canvasW = (pillW + 4 * _dpr).ceil();
    final canvasH = (pillH + tailH + 4 * _dpr).ceil();

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final bg = selected ? const Color(0xFFB45309) : const Color(0xFFD97706);
    final rect = RRect.fromRectAndRadius(
      Rect.fromLTWH(2 * _dpr, 1 * _dpr, pillW, pillH),
      Radius.circular(pillH / 2),
    );
    canvas.drawRRect(
      rect.shift(Offset(0, 1.5 * _dpr)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.25)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 2 * _dpr),
    );
    canvas.drawRRect(rect, Paint()..color = bg);
    canvas.drawRRect(
      rect,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4 * _dpr,
    );

    final tipX = 2 * _dpr + pillW / 2;
    final tipY = 1 * _dpr + pillH;
    final path = ui.Path()
      ..moveTo(tipX - 4 * _dpr, tipY - 1)
      ..lineTo(tipX, tipY + tailH)
      ..lineTo(tipX + 4 * _dpr, tipY - 1)
      ..close();
    canvas.drawPath(path, Paint()..color = bg);

    // Draw crisp pause bars (||) without depending on font emoji glyphs.
    final barLeft = 2 * _dpr + padH;
    final barTop = 1 * _dpr + (pillH - 8.5 * _dpr) / 2;
    final barPaint = Paint()..color = Colors.white;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(barLeft, barTop, 2.4 * _dpr, 8.5 * _dpr),
        Radius.circular(1 * _dpr),
      ),
      barPaint,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(barLeft + 4.2 * _dpr, barTop, 2.4 * _dpr, 8.5 * _dpr),
        Radius.circular(1 * _dpr),
      ),
      barPaint,
    );

    canvas.drawParagraph(
      para,
      Offset(2 * _dpr + padH + iconW + iconGap, 1 * _dpr + padV),
    );
    final img = await recorder.endRecording().toImage(canvasW, canvasH);
    final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    return BitmapDescriptor.bytes(bytes!.buffer.asUint8List(), imagePixelRatio: _dpr);
  }

  Future<void> _loadStopBitmaps() async {
    for (final c in _stopClusters) {
      final label = c.count > 1
          ? '${c.primary.dwellLabel} ×${c.count}'
          : c.primary.dwellLabel;
      for (final sel in const <bool>[false, true]) {
        final key = '${label}_$sel';
        if (!_stopBitmaps.containsKey(key)) {
          _stopBitmaps[key] = await _composeStopPillBitmap(label, selected: sel);
        }
      }
    }
  }

  void _onAnimTick() {
    if (!mounted || _points.length < 2) return;
    final target = _segmentBearing(_currentIndex);
    _displayedBearing = _easeBearing(_displayedBearing, target, 0.22);

    if (_followCar && _mapController != null) {
      _moveCamera(_animatedPoint);
    }
    setState(() {});
  }

  void _onAnimStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    if (_currentIndex < _points.length - 2) {
      _currentIndex++;
      _updatePlaybackStopCallout();
      if (_currentIndex != _lastPolylineIndex) {
        _rebuildPolylines();
      }
      _animController.forward(from: 0);
    } else {
      _currentIndex = _points.length - 1;
      _playing = false;
      _rebuildPolylines();
      setState(() {});
    }
  }

  void _updatePlaybackStopCallout() {
    if (_stopClusters.isEmpty || _points.isEmpty) return;
    final carPos = _points[_currentIndex];
    BriefStopCluster? nearby;
    var bestMeters = 45.0;
    for (final c in _stopClusters) {
      final d = distanceMeters(
        carPos.latitude,
        carPos.longitude,
        c.point.latitude,
        c.point.longitude,
      );
      if (d <= bestMeters) {
        bestMeters = d;
        nearby = c;
      }
    }
    _autoPopupCluster = nearby;
  }

  Future<void> _loadTrail() async {
    final vehicle = _vehicle;
    if (vehicle == null) return;
    _animController.stop();
    _animController.value = 0;
    setState(() {
      _loading = true;
      _error = '';
      _points = <VehicleTrackPoint>[];
      _cumKm = const <double>[];
      _briefStops = const <BriefStopPin>[];
      _stopClusters = const <BriefStopCluster>[];
      _topOverspeeds = const <OverspeedViolation>[];
      _selectedOverspeed = null;
      _selectedCluster = null;
      _autoPopupCluster = null;
      _currentIndex = 0;
      _lastPolylineIndex = -1;
      _playing = false;
      _followCar = true;
      _polylines = <Polyline>{};
      _staticMarkers = <Marker>{};
    });

    try {
      final fetched = await _repo.fetchTripHistoryTrail(
        imei: vehicle.imei,
        from: _from,
        to: _to,
      );
      final briefStops = extractBriefStops(fetched, minDwellSeconds: 120);
      final points = _compactPlaybackPoints(fetched);
      final clusters = buildSmartReplayStops(briefStops, maxMarkers: 6);
      final overspeedLimit = vehicle.overspeedLimit > 0 ? vehicle.overspeedLimit : 60;
      final topOverspeeds = extractTopOverspeedViolations(
        points,
        speedLimitKmh: overspeedLimit,
        maxViolations: 5,
      );
      final cum = _computeCumulativeKm(points);

      _stopClusters = clusters;
      await _loadStopBitmaps();

      if (!mounted) return;
      setState(() {
        _points = points;
        _cumKm = cum;
        _briefStops = briefStops;
        _stopClusters = clusters;
        _topOverspeeds = topOverspeeds;
        _loading = false;
        _displayedBearing = _segmentBearing(0);
      });

      _rebuildPolylines();
      _rebuildStaticMarkers();
      if (mounted) setState(() {});

      if (points.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          if (!mounted) return;
          if (widget.autoPlay && points.length >= 2) {
            await _fitBounds();
            if (!mounted) return;
            _followCar = true;
            setState(() => _playing = true);
            _animController.forward(from: 0);
          } else {
            await _fitBounds();
          }
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  /// Preserve every turning/moving sample and stop endpoints while collapsing
  /// stationary parked jitter so animated playback glides smoothly through stops
  /// without getting trapped for minutes on identical 0 km/h pings.
  List<VehicleTrackPoint> _compactPlaybackPoints(List<VehicleTrackPoint> pts) {
    if (pts.length < 2) return pts;
    final out = <VehicleTrackPoint>[pts.first];
    for (var i = 1; i < pts.length; i++) {
      final prev = out.last;
      final cur = pts[i];
      if (!cur.hasPoint) continue;
      final d = distanceMeters(
        prev.latitude,
        prev.longitude,
        cur.latitude,
        cur.longitude,
      );
      if (d < 5 && cur.speed < 2 && prev.speed < 2 && i < pts.length - 1) {
        continue;
      }
      if ((prev.latitude - cur.latitude).abs() > 1e-6 ||
          (prev.longitude - cur.longitude).abs() > 1e-6 ||
          i == pts.length - 1) {
        out.add(cur);
      }
    }
    return out;
  }

  List<double> _computeCumulativeKm(List<VehicleTrackPoint> pts) {
    if (pts.isEmpty) return const <double>[];
    final out = List<double>.filled(pts.length, 0);
    for (var i = 1; i < pts.length; i++) {
      final stepKm = distanceMeters(
            pts[i - 1].latitude,
            pts[i - 1].longitude,
            pts[i].latitude,
            pts[i].longitude,
          ) /
          1000.0;
      out[i] = out[i - 1] + stepKm;
    }
    return out;
  }

  DateTime _dayStart(DateTime d) => DateTime(d.year, d.month, d.day);
  DateTime _dayEnd(DateTime d) => DateTime(d.year, d.month, d.day, 23, 59, 59);
  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  String _windowLabel() {
    String dm(DateTime d) =>
        '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';
    if (_isSameDay(_from, _to)) {
      if (_isSameDay(_from, DateTime.now())) return 'Today';
      return dm(_from);
    }
    return '${dm(_from)} - ${dm(_to)}';
  }

  Future<void> _pickWindow() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: now.subtract(const Duration(days: 90)),
      lastDate: now,
      initialDateRange: DateTimeRange(start: _from, end: _to),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _from = _dayStart(picked.start);
      _to = _isSameDay(picked.end, now) ? now : _dayEnd(picked.end);
    });
    _loadTrail();
  }

  void _togglePlay() {
    if (_points.length < 2) return;
    if (_playing) {
      _animController.stop();
      setState(() => _playing = false);
      return;
    }
    if (_currentIndex >= _points.length - 1) {
      _currentIndex = 0;
      _animController.value = 0;
      _displayedBearing = _segmentBearing(0);
      _rebuildPolylines();
    }
    _selectedCluster = null;
    _followCar = true;
    setState(() => _playing = true);
    _moveCamera(_animatedPoint);
    _animController.forward(from: _animController.value);
  }

  void _setSpeed(double mult) {
    setState(() => _speedMultiplier = mult);
    _animController.duration = _segmentDuration;
    if (_playing) {
      _animController.forward(from: _animController.value);
    }
  }

  LatLng get _animatedPoint {
    if (_points.isEmpty) return const LatLng(30.9, 75.8);
    if (_currentIndex >= _points.length - 1) {
      final last = _points.last;
      return LatLng(last.latitude, last.longitude);
    }
    final a = _points[_currentIndex];
    final b = _points[_currentIndex + 1];
    final t = _animController.value;
    return LatLng(
      a.latitude + (b.latitude - a.latitude) * t,
      a.longitude + (b.longitude - a.longitude) * t,
    );
  }

  double _segmentBearing(int index) {
    if (_points.length < 2) return _displayedBearing;
    final i = index.clamp(0, _points.length - 2);
    final a = _points[i];
    final b = _points[i + 1];
    if (a.latitude == b.latitude && a.longitude == b.longitude) {
      return _displayedBearing;
    }
    return bearingDegrees(a.latitude, a.longitude, b.latitude, b.longitude);
  }

  double _easeBearing(double current, double target, double t) {
    var delta = target - current;
    if (delta > 180) delta -= 360;
    if (delta < -180) delta += 360;
    return (current + delta * t + 360) % 360;
  }

  Color _speedColor(double kmh) {
    if (kmh <= 30) return const Color(0xFF16A34A);
    if (kmh <= 60) return const Color(0xFFF59E0B);
    return const Color(0xFFEF4444);
  }

  void _moveCamera(LatLng target) {
    final ctrl = _mapController;
    if (ctrl == null) return;
    _programmaticMove = true;
    unawaited(
      ctrl
          .moveCamera(CameraUpdate.newLatLng(target))
          .whenComplete(() => _programmaticMove = false),
    );
  }

  Future<void> _fitBounds() async {
    final ctrl = _mapController;
    if (ctrl == null || _points.isEmpty) return;
    if (_points.length == 1) {
      _programmaticMove = true;
      await ctrl.animateCamera(
        CameraUpdate.newLatLngZoom(
          LatLng(_points.first.latitude, _points.first.longitude),
          15,
        ),
      );
      _programmaticMove = false;
      return;
    }
    var south = _points.first.latitude;
    var north = _points.first.latitude;
    var west = _points.first.longitude;
    var east = _points.first.longitude;
    for (final p in _points) {
      if (p.latitude < south) south = p.latitude;
      if (p.latitude > north) north = p.latitude;
      if (p.longitude < west) west = p.longitude;
      if (p.longitude > east) east = p.longitude;
    }
    _programmaticMove = true;
    try {
      await ctrl.animateCamera(
        CameraUpdate.newLatLngBounds(
          LatLngBounds(
            southwest: LatLng(south, west),
            northeast: LatLng(north, east),
          ),
          64,
        ),
      );
    } catch (_) {}
    _programmaticMove = false;
  }

  void _rebuildPolylines() {
    if (_points.length < 2) {
      _polylines = <Polyline>{};
      return;
    }
    _lastPolylineIndex = _currentIndex;
    final allLatLng = <LatLng>[
      for (final p in _points) LatLng(p.latitude, p.longitude),
    ];

    final out = <Polyline>{
      Polyline(
        polylineId: const PolylineId('route_base'),
        points: allLatLng,
        color: const Color(0xFF64748B).withValues(alpha: 0.35),
        width: 4,
        jointType: JointType.round,
        startCap: Cap.roundCap,
        endCap: Cap.roundCap,
      ),
    };

    final endIdx = (_currentIndex + 1).clamp(1, _points.length);
    if (endIdx >= 2) {
      var runStart = 0;
      var runCol = _speedColor(_points[0].speed);
      var runCount = 0;
      for (var i = 1; i <= endIdx; i++) {
        final col = i < endIdx ? _speedColor(_points[i].speed) : null;
        if (col != runCol) {
          final from = runStart == 0 ? 0 : runStart - 1;
          if (i - from >= 2) {
            out.add(
              Polyline(
                polylineId: PolylineId('run_${runCount++}'),
                points: allLatLng.sublist(from, i),
                color: runCol,
                width: 5,
                jointType: JointType.round,
                startCap: Cap.roundCap,
                endCap: Cap.roundCap,
              ),
            );
          }
          runStart = i;
          if (col != null) runCol = col;
        }
      }
    }
    _polylines = out;
  }

  void _rebuildStaticMarkers() {
    if (_points.isEmpty) {
      _staticMarkers = <Marker>{};
      return;
    }
    final out = <Marker>{
      Marker(
        markerId: const MarkerId('start'),
        position: LatLng(_points.first.latitude, _points.first.longitude),
        icon: _startBitmap ??
            BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen),
        anchor: const Offset(0.5, 0.5),
        zIndexInt: 1,
        infoWindow: InfoWindow(title: 'Start · ${_formatClock(_points.first.createdAt)}'),
      ),
      Marker(
        markerId: const MarkerId('end'),
        position: LatLng(_points.last.latitude, _points.last.longitude),
        icon: _endBitmap ??
            BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed),
        anchor: const Offset(0.5, 0.5),
        zIndexInt: 1,
        infoWindow: InfoWindow(title: 'End · ${_formatClock(_points.last.createdAt)}'),
      ),
    };

    for (var i = 0; i < _stopClusters.length; i++) {
      final cluster = _stopClusters[i];
      final label = cluster.count > 1
          ? '${cluster.primary.dwellLabel} ×${cluster.count}'
          : cluster.primary.dwellLabel;
      final isSel = _selectedCluster == cluster;
      final icon = _stopBitmaps['${label}_$isSel'] ??
          BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueOrange);
      out.add(
        Marker(
          markerId: MarkerId('stop_$i'),
          position: LatLng(cluster.point.latitude, cluster.point.longitude),
          icon: icon,
          anchor: const Offset(0.5, 1.0),
          zIndexInt: isSel ? 4 : 2,
          onTap: () {
            _animController.stop();
            final targetIdx = _closestIndexForPoint(
              cluster.point.latitude,
              cluster.point.longitude,
            );
            setState(() {
              _playing = false;
              _followCar = false;
              _selectedCluster = cluster;
              _selectedClusterStopIndex = 0;
              _autoPopupCluster = null;
              _selectedOverspeed = null;
              _currentIndex = targetIdx;
            });
            _rebuildPolylines();
            _rebuildStaticMarkers();
            _moveCamera(LatLng(cluster.point.latitude, cluster.point.longitude));
          },
        ),
      );
    }
    if (_selectedOverspeed != null) {
      final v = _selectedOverspeed!;
      out.add(
        Marker(
          markerId: const MarkerId('overspeed_focus'),
          position: LatLng(v.point.latitude, v.point.longitude),
          icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed),
          zIndexInt: 5,
          infoWindow: InfoWindow(
            title: '${v.peakSpeed} km/h (Limit ${v.limitKmh})',
            snippet: v.timeLabel.isNotEmpty ? 'At ${v.timeLabel}' : null,
          ),
        ),
      );
    }
    _staticMarkers = out;
  }

  Future<void> _jumpToOverspeed(OverspeedViolation violation) async {
    _animController.stop();
    _animController.value = 0;
    setState(() {
      _playing = false;
      _followCar = false;
      _selectedCluster = null;
      _autoPopupCluster = null;
      _selectedOverspeed = violation;
      _currentIndex = violation.pointIndex.clamp(0, _points.length - 1);
      _displayedBearing = _segmentBearing(_currentIndex);
    });
    _rebuildPolylines();
    _rebuildStaticMarkers();
    final ctrl = _mapController;
    if (ctrl != null) {
      _programmaticMove = true;
      try {
        await ctrl.animateCamera(
          CameraUpdate.newLatLngZoom(
            LatLng(violation.point.latitude, violation.point.longitude),
            17,
          ),
        );
      } catch (_) {}
      Future<void>.delayed(const Duration(milliseconds: 700), () {
        _programmaticMove = false;
      });
    }
  }

  void _showOverspeedSheet() {
    if (_topOverspeeds.isEmpty) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.red.withValues(alpha: 0.12),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        LucideIcons.gauge,
                        color: Colors.red,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          const Text(
                            'Top Overspeed Violations',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 15,
                            ),
                          ),
                          Text(
                            'Tap any violation to jump directly to its map spot (>${_topOverspeeds.first.limitKmh} km/h)',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: Colors.grey.shade600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: _topOverspeeds.length,
                    separatorBuilder: (ctx, i) => const Divider(height: 1),
                    itemBuilder: (_, index) {
                      final v = _topOverspeeds[index];
                      return ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 4,
                        ),
                        leading: Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: Colors.red.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            '${v.peakSpeed}',
                            style: const TextStyle(
                              color: Colors.red,
                              fontWeight: FontWeight.w900,
                              fontSize: 14,
                            ),
                          ),
                        ),
                        title: Row(
                          children: <Widget>[
                            Text(
                              '#${index + 1} Peak ${v.peakSpeed} km/h',
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 13.5,
                              ),
                            ),
                            const SizedBox(width: 6),
                            if (v.timeLabel.isNotEmpty)
                              Text(
                                '· ${v.timeLabel}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.grey.shade600,
                                ),
                              ),
                          ],
                        ),
                        subtitle: LiveAddressText(
                          latitude: v.point.latitude,
                          longitude: v.point.longitude,
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Colors.grey.shade600,
                          ),
                        ),
                        trailing: const Icon(
                          Icons.my_location_rounded,
                          color: AppTheme.primaryBlue,
                          size: 18,
                        ),
                        onTap: () {
                          Navigator.of(ctx).pop();
                          _jumpToOverspeed(v);
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  int _closestIndexForPoint(double lat, double lng) {
    if (_points.isEmpty) return 0;
    var bestIdx = 0;
    var bestDist = double.infinity;
    for (var i = 0; i < _points.length; i++) {
      final d = distanceMeters(_points[i].latitude, _points[i].longitude, lat, lng);
      if (d < bestDist) {
        bestDist = d;
        bestIdx = i;
      }
    }
    return bestIdx;
  }

  String _formatClock(String raw) {
    final clean = raw.trim();
    if (clean.length >= 16) return clean.substring(11, 16);
    return clean;
  }

  static IconData _vehicleIconData(String? type) {
    final t = (type ?? '').toLowerCase();
    if (t.contains('truck') || t.contains('lorry') || t.contains('tipper')) {
      return LucideIcons.truck;
    }
    if (t.contains('bus')) return LucideIcons.bus;
    if (t.contains('bike') || t.contains('motorcycle') || t.contains('scooter')) {
      return LucideIcons.bike;
    }
    return LucideIcons.car;
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.autoPlay ? strings.t('today_path') : strings.t('trip_replay'),
        ),
      ),
      body: _vehicle == null
          ? _VehiclePicker(
              onPick: (v) {
                setState(() => _vehicle = v);
                unawaited(_prepareBitmaps());
                unawaited(_loadTrail());
              },
            )
          : Column(
              children: <Widget>[
                _buildVehicleTopBar(strings),
                Expanded(child: _buildMap()),
                _buildControls(strings),
              ],
            ),
    );
  }

  Widget _buildVehicleTopBar(AppStrings strings) {
    final v = _vehicle!;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      color: Theme.of(context).appBarTheme.backgroundColor,
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 38,
            height: 38,
            child: v.vehicleIconUrl.isNotEmpty
                ? CachedNetworkImage(
                    imageUrl: v.statusIconUrl.isNotEmpty
                        ? v.statusIconUrl
                        : v.vehicleIconUrl,
                    fit: BoxFit.contain,
                    errorWidget: (c, u, e) => Icon(
                      _vehicleIconData(v.vehicleType),
                      size: 20,
                      color: AppTheme.primaryBlue,
                    ),
                  )
                : Icon(
                    _vehicleIconData(v.vehicleType),
                    size: 20,
                    color: AppTheme.primaryBlue,
                  ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  v.registrationNumber.isNotEmpty
                      ? v.registrationNumber
                      : v.displayName,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '${v.vehicleType.isNotEmpty ? v.vehicleType : 'Vehicle'}'
                  '${_stopClusters.isNotEmpty ? ' · ${strings.tf('key_stops_n', {'n': '${_stopClusters.length}'})}' : ''}',
                  style: TextStyle(
                    fontSize: 11,
                    color: Colors.grey.shade600,
                    fontWeight: FontWeight.w500,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          TextButton.icon(
            onPressed: _loading ? null : _pickWindow,
            icon: const Icon(LucideIcons.calendar, size: 15),
            label: Text(_windowLabel()),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
          ),
          TextButton(
            onPressed: () => setState(() => _vehicle = null),
            child: Text(strings.t('change')),
          ),
        ],
      ),
    );
  }

  Widget _buildMap() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error.isNotEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              const Icon(LucideIcons.alertTriangle, color: Colors.red, size: 44),
              const SizedBox(height: 16),
              Text(_error, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: _loadTrail,
                child: Text(AppStrings.of(context).t('retry')),
              ),
            ],
          ),
        ),
      );
    }
    if (_points.isEmpty) {
      return Center(
        child: Text(
          AppStrings.of(context).t('no_trip_data'),
          style: const TextStyle(color: Colors.grey),
        ),
      );
    }

    final point = _points[_currentIndex];
    final activeStopBanner = _selectedCluster ?? _autoPopupCluster;
    final coveredKm = _cumKm.isNotEmpty ? _cumKm[_currentIndex] : 0.0;
    final totalKm = _cumKm.isNotEmpty ? _cumKm.last : 0.0;

    final markers = <Marker>{
      ..._staticMarkers,
      Marker(
        markerId: const MarkerId('replay_vehicle'),
        position: _animatedPoint,
        icon: _vehicleBitmap ??
            BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
        anchor: const Offset(0.5, 0.5),
        rotation: _displayedBearing,
        flat: true,
        zIndexInt: 5,
      ),
    };

    return Stack(
      children: <Widget>[
        GoogleMap(
          initialCameraPosition: CameraPosition(
            target: LatLng(_points.first.latitude, _points.first.longitude),
            zoom: 14.5,
          ),
          mapType: _satellite ? MapType.hybrid : MapType.normal,
          buildingsEnabled: false,
          zoomControlsEnabled: false,
          mapToolbarEnabled: false,
          compassEnabled: false,
          myLocationButtonEnabled: false,
          markers: markers,
          polylines: _polylines,
          padding: const EdgeInsets.only(top: 56, bottom: 16),
          onMapCreated: (ctrl) {
            _mapController = ctrl;
            unawaited(_fitBounds());
          },
          onCameraMove: (_) {},
          onCameraMoveStarted: () {
            if (!_programmaticMove && _followCar) {
              setState(() => _followCar = false);
            }
          },
          gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
            Factory<EagerGestureRecognizer>(() => EagerGestureRecognizer()),
          },
        ),
        // Top-left live telemetry HUD (speed color pill + time + km)
        Positioned(
          top: 10,
          left: 10,
          right: 60,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Material(
              color: Theme.of(context).cardColor.withValues(alpha: 0.94),
              borderRadius: BorderRadius.circular(14),
              elevation: 4,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: _speedColor(point.speed).withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '${point.speed.round()} km/h',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w900,
                          color: _speedColor(point.speed),
                        ),
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(LucideIcons.clock3, size: 12, color: Colors.grey.shade600),
                        const SizedBox(width: 4),
                        Text(
                          _formatClock(point.createdAt),
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const Icon(LucideIcons.navigation, size: 12, color: AppTheme.primaryBlue),
                        const SizedBox(width: 4),
                        Text(
                          '${coveredKm.toStringAsFixed(1)} / ${totalKm.toStringAsFixed(1)} km',
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        // Top-right map controls (fit route + satellite toggle)
        Positioned(
          top: 10,
          right: 10,
          child: Column(
            children: <Widget>[
              _ReplayCtrlCircle(
                icon: LucideIcons.maximize2,
                active: false,
                onTap: () {
                  setState(() => _followCar = false);
                  unawaited(_fitBounds());
                },
              ),
              const SizedBox(height: 8),
              _ReplayCtrlCircle(
                icon: Icons.layers_outlined,
                active: _satellite,
                onTap: () => setState(() => _satellite = !_satellite),
              ),
            ],
          ),
        ),
        if (_topOverspeeds.isNotEmpty)
          Positioned(
            top: 64,
            left: 10,
            child: Material(
              color: Colors.red.shade600,
              borderRadius: BorderRadius.circular(20),
              elevation: 4,
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: _showOverspeedSheet,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 7,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const Icon(
                        LucideIcons.gauge,
                        size: 14,
                        color: Colors.white,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '${_topOverspeeds.length} Overspeed · ${_topOverspeeds.first.peakSpeed} km/h',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (!_followCar && _playing)
          Positioned(
            right: 12,
            bottom: activeStopBanner != null ? 92 : 14,
            child: Material(
              color: AppTheme.primaryBlue,
              borderRadius: BorderRadius.circular(20),
              elevation: 4,
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () {
                  setState(() => _followCar = true);
                  _moveCamera(_animatedPoint);
                },
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(Icons.my_location, size: 14, color: Colors.white),
                      SizedBox(width: 5),
                      Text(
                        'Follow',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        // Smart stop callout card (tapped OR triggered automatically past a halt)
        if (activeStopBanner != null)
          _buildStopPopupCard(activeStopBanner),
      ],
    );
  }

  Widget _buildStopPopupCard(BriefStopCluster cluster) {
    final idx = _selectedCluster == cluster
        ? _selectedClusterStopIndex.clamp(0, cluster.stops.length - 1)
        : 0;
    final stop = cluster.stops[idx];
    return Positioned(
      left: 10,
      right: 10,
      bottom: 10,
      child: Material(
        color: Theme.of(context).cardColor.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(16),
        elevation: 6,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: Row(
            children: <Widget>[
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFFFEF3C7),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.pause_circle_filled,
                  size: 20,
                  color: Color(0xFFD97706),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      'Stopped ${stop.dwellLabel} · ${stop.timeRangeLabel}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 2),
                    LiveAddressText(
                      key: ValueKey(
                        '${stop.latitude.toStringAsFixed(4)},${stop.longitude.toStringAsFixed(4)}',
                      ),
                      latitude: stop.latitude,
                      longitude: stop.longitude,
                      placeholderText: 'Looking up location...',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.grey.shade700,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 2,
                    ),
                  ],
                ),
              ),
              if (_selectedCluster == cluster && cluster.count > 1) ...<Widget>[
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.chevron_left, size: 20),
                  onPressed: () {
                    final nextIdx =
                        (idx - 1 + cluster.stops.length) % cluster.stops.length;
                    setState(() {
                      _selectedClusterStopIndex = nextIdx;
                      _currentIndex = _closestIndexForPoint(
                        cluster.stops[nextIdx].latitude,
                        cluster.stops[nextIdx].longitude,
                      );
                    });
                    _rebuildPolylines();
                  },
                ),
                Text(
                  '${idx + 1}/${cluster.count}',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.chevron_right, size: 20),
                  onPressed: () {
                    final nextIdx = (idx + 1) % cluster.stops.length;
                    setState(() {
                      _selectedClusterStopIndex = nextIdx;
                      _currentIndex = _closestIndexForPoint(
                        cluster.stops[nextIdx].latitude,
                        cluster.stops[nextIdx].longitude,
                      );
                    });
                    _rebuildPolylines();
                  },
                ),
              ],
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close, size: 18),
                onPressed: () => setState(() {
                  _selectedCluster = null;
                  _autoPopupCluster = null;
                  _rebuildStaticMarkers();
                }),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildControls(AppStrings strings) {
    if (_points.isEmpty) return const SizedBox.shrink();
    final point = _points[_currentIndex];
    final progress = _points.length <= 1
        ? 1.0
        : (_currentIndex + _animController.value) / (_points.length - 1);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 10,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _buildSpeedLegend(),
            const SizedBox(height: 6),
            _buildSpeedGraph(),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              ),
              child: Slider(
                value: progress.clamp(0, 1),
                onChanged: (v) {
                  final wasPlaying = _playing;
                  _animController.stop();
                  final i = (v * (_points.length - 1)).round();
                  setState(() {
                    _currentIndex = i;
                    _playing = false;
                    _displayedBearing = _segmentBearing(i);
                    _updatePlaybackStopCallout();
                  });
                  _animController.value = 0;
                  _rebuildPolylines();
                  _moveCamera(LatLng(_points[i].latitude, _points[i].longitude));
                  if (wasPlaying && i < _points.length - 1) {
                    setState(() => _playing = true);
                    _animController.forward(from: 0);
                  }
                },
              ),
            ),
            Row(
              children: <Widget>[
                IconButton(
                  iconSize: 36,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: _togglePlay,
                  icon: Icon(
                    _playing
                        ? Icons.pause_circle_filled
                        : Icons.play_circle_fill,
                    color: AppTheme.primaryBlue,
                  ),
                  tooltip: _playing ? strings.t('pause') : strings.t('play'),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '${point.speed.round()} km/h  ·  ${_formatClock(point.createdAt)}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 12.5,
                        ),
                      ),
                      Text(
                        'Point ${_currentIndex + 1} / ${_points.length}'
                        '${_briefStops.isNotEmpty ? ' · ${_briefStops.length} halts (${_stopClusters.length} pinned)' : ''}',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ],
                  ),
                ),
                _speedChip(1),
                const SizedBox(width: 4),
                _speedChip(2),
                const SizedBox(width: 4),
                _speedChip(4),
                const SizedBox(width: 4),
                _speedChip(8),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSpeedLegend() {
    Widget dot(Color c, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: c, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: Colors.grey.shade600,
          ),
        ),
      ],
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: <Widget>[
        dot(const Color(0xFF16A34A), '0–30 km/h'),
        dot(const Color(0xFFF59E0B), '30–60 km/h'),
        dot(const Color(0xFFEF4444), '>60 km/h'),
        dot(const Color(0xFFD97706), 'Key Stops'),
      ],
    );
  }

  Widget _buildSpeedGraph() {
    if (_points.length < 2) return const SizedBox.shrink();
    var maxSpeed = 10.0;
    final spots = <FlSpot>[];
    for (var i = 0; i < _points.length; i++) {
      final s = _points[i].speed.toDouble();
      if (s > maxSpeed) maxSpeed = s;
      spots.add(FlSpot(i.toDouble(), s));
    }
    return SizedBox(
      height: 46,
      child: LineChart(
        LineChartData(
          minY: 0,
          maxY: maxSpeed * 1.15,
          minX: 0,
          maxX: (_points.length - 1).toDouble(),
          gridData: const FlGridData(show: false),
          titlesData: const FlTitlesData(show: false),
          borderData: FlBorderData(show: false),
          lineTouchData: const LineTouchData(enabled: false),
          lineBarsData: <LineChartBarData>[
            LineChartBarData(
              spots: spots,
              isCurved: true,
              barWidth: 2,
              color: AppTheme.primaryBlue,
              dotData: const FlDotData(show: false),
              belowBarData: BarAreaData(
                show: true,
                color: AppTheme.primaryBlue.withValues(alpha: 0.12),
              ),
            ),
          ],
          extraLinesData: ExtraLinesData(
            verticalLines: <VerticalLine>[
              VerticalLine(
                x: _currentIndex.toDouble(),
                color: AppColors.orange,
                strokeWidth: 2,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _speedChip(double mult) {
    final selected = _speedMultiplier == mult;
    final colorScheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: () => _setSpeed(mult),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? AppTheme.primaryBlue
              : colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          '${mult.toInt()}x',
          style: TextStyle(
            color: selected ? Colors.white : colorScheme.onSurface,
            fontWeight: FontWeight.w800,
            fontSize: 11.5,
          ),
        ),
      ),
    );
  }
}

class _ReplayCtrlCircle extends StatelessWidget {
  const _ReplayCtrlCircle({
    required this.icon,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: active ? AppTheme.primaryBlue : (theme.cardTheme.color ?? theme.cardColor),
      elevation: 3,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(9),
          child: Icon(
            icon,
            size: 19,
            color: active ? Colors.white : AppTheme.primaryBlue,
          ),
        ),
      ),
    );
  }
}

class _VehiclePicker extends StatelessWidget {
  const _VehiclePicker({required this.onPick});
  final ValueChanged<VehicleRecord> onPick;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<VehicleCubit, VehicleState>(
      builder: (context, state) {
        final vehicles = state.vechileListModel?.data ?? <VehicleRecord>[];
        if (vehicles.isEmpty) {
          if (state is VehicleLoadingState) {
            return const Center(child: CircularProgressIndicator());
          }
          return Center(
            child: Text(AppStrings.of(context).t('no_vehicles_available')),
          );
        }
        return ListView.separated(
          padding: const EdgeInsets.all(16),
          itemCount: vehicles.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (_, i) {
            final v = vehicles[i];
            return ListTile(
              leading: SizedBox(
                width: 40,
                height: 40,
                child: v.vehicleIconUrl.isNotEmpty
                    ? CachedNetworkImage(
                        imageUrl: v.vehicleIconUrl,
                        fit: BoxFit.contain,
                        errorWidget: (c, u, e) => Icon(
                          _TripReplayScreenState._vehicleIconData(
                            v.vehicleType,
                          ),
                        ),
                      )
                    : Icon(
                        _TripReplayScreenState._vehicleIconData(v.vehicleType),
                      ),
              ),
              title: Text(
                v.registrationNumber.isNotEmpty
                    ? v.registrationNumber
                    : v.displayName,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: Text(
                '${v.vehicleType.isNotEmpty ? v.vehicleType : 'Vehicle'} • ${v.name.isNotEmpty ? v.name : v.displayName}',
                style: TextStyle(
                  fontSize: 12,
                  color: Colors.grey.shade600,
                  fontWeight: FontWeight.w500,
                ),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => onPick(v),
            );
          },
        );
      },
    );
  }
}
