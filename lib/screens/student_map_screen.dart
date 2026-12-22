import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:fleet_monitor/constant/app_theme.dart';
import 'package:fleet_monitor/constant/preferences.dart';
import 'package:fleet_monitor/cubits/alerts_cubit/alerts_cubit.dart';
import 'package:fleet_monitor/cubits/auth_cubit/auth_cubit.dart';
import 'package:fleet_monitor/cubits/home_cubit/home_cubit.dart';
import 'package:fleet_monitor/cubits/profile_cubit/profile_cubit.dart';
import 'package:fleet_monitor/cubits/single_track_cubit/single_track_cubit.dart';
import 'package:fleet_monitor/cubits/vehicles_cubit/vehicle_cubit.dart';
import 'package:fleet_monitor/l10n/app_strings.dart';
import 'package:fleet_monitor/models/route_stop_model.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';
import 'package:fleet_monitor/repositorys/single_track_repository.dart';
import 'package:fleet_monitor/repositorys/vehicle_repository.dart';
import 'package:fleet_monitor/screens/login_screen.dart';
import 'package:fleet_monitor/screens/profile_screen.dart';
import 'package:fleet_monitor/screens/trip_replay_screen.dart';
import 'package:fleet_monitor/services/lifecycle_refresh.dart';
import 'package:fleet_monitor/services/local_notification.dart';
import 'package:fleet_monitor/services/sse_client.dart';
import 'package:fleet_monitor/widgets/google_fleet_map.dart';
import 'package:fleet_monitor/widgets/live_address_text.dart';
import 'package:fleet_monitor/widgets/map_motion.dart';
import 'package:fleet_monitor/widgets/native_vehicle_map.dart' show MapStopPin;
import 'package:fleet_monitor/widgets/parent_pin_picker.dart';
import 'package:fleet_monitor/widgets/resilient_web_view.dart';
import 'package:fleet_monitor/widgets/today_journey_drawer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gmaps;
import 'package:latlong2/latlong.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:share_plus/share_plus.dart';
import 'package:webview_flutter/webview_flutter.dart';

bool get _isStudentTest =>
    WidgetsBinding.instance.runtimeType.toString().contains('Test');

TextStyle _parentDisplay({
  required double fontSize,
  FontWeight fontWeight = FontWeight.w700,
  Color? color,
  double? letterSpacing,
  double? height,
  List<FontFeature>? fontFeatures,
}) {
  final base = TextStyle(
    fontSize: fontSize,
    fontWeight: fontWeight,
    color: color,
    letterSpacing: letterSpacing,
    height: height,
    fontFeatures: fontFeatures,
  );
  return _isStudentTest ? base : GoogleFonts.plusJakartaSans(textStyle: base);
}

TextStyle _parentBody({
  required double fontSize,
  FontWeight fontWeight = FontWeight.w500,
  Color? color,
  double? letterSpacing,
  double? height,
}) {
  final base = TextStyle(
    fontSize: fontSize,
    fontWeight: fontWeight,
    color: color,
    letterSpacing: letterSpacing,
    height: height,
  );
  return _isStudentTest ? base : GoogleFonts.inter(textStyle: base);
}

/// Locked single-map home for a "student / parent" sub-user.
/// Designed specifically for school parents tracking their child's bus:
///  • Executive bus identity & live status header (with protected Sign Out)
///  • Real-time SSE + silent poll + recent road trail behind the bus
///  • Clear "My Stop" ETA & arrival-alert bell pill
///  • Docked bottom bus location & quick-action bar (Live street address,
///    Today's Journey stops, Today Path replay, and WhatsApp Live Bus Share)
class StudentMapScreen extends StatefulWidget {
  const StudentMapScreen({super.key});

  static const String routeName = '/student-map';

  @override
  State<StudentMapScreen> createState() => _StudentMapScreenState();
}

class _StudentMapScreenState extends State<StudentMapScreen> {
  final VehicleRepository _vehicleRepository = VehicleRepository();
  final SingleTrackRepository _trackRepository = SingleTrackRepository();

  VehicleRecord? _vehicle;
  WebViewController? _webController;
  String? _webUrl;
  bool _loading = true;
  bool _webLoading = true;
  bool _forceNativeFallback = false;
  Timer? _webWatchdog;
  bool _loggingOut = false;
  int _recenterTick = 0;
  bool _trafficOn = false;

  SseClient? _sseClient;
  StreamSubscription<SseEvent>? _sseSub;
  DateTime? _lastLiveAt;
  LifecycleRefresh? _liveRefresh;
  final List<LatLng> _historyTrail = <LatLng>[];
  final List<LatLng> _liveTrail = <LatLng>[];
  int _liveTrailVehicleId = 0;
  static const int _liveTrailMax = 300;

  List<RouteStop> _routeStops = <RouteStop>[];
  List<StopSkipRecord> _mySkips = <StopSkipRecord>[];
  BusDelayBanner? _activeDelay;
  List<TimelineEvent> _timeline = <TimelineEvent>[];
  int? _myStopId;
  bool _myStopAlert = false;
  int _myStopLeadMetres = 0;
  StopEta? _stopEta;
  Timer? _etaTimer;
  bool _showPinPrompt = false;
  int _pinDismissCount = 0;
  bool _pinningCurrentLoc = false;
  bool _dismissedHaltProof = false;

  StatusSmoother _statusSmoother = StatusSmoother();
  String _smoothedStatusKey = '';
  String _smoothedImei = '';
  Timer? _statusSyncTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        CustomNotificationSoundService().markLaunchGateOpen();
      } catch (_) {}
    });
    LocalStorage.readValue('map_traffic_on').then((v) {
      if (mounted && v == '1' && !_trafficOn) {
        setState(() => _trafficOn = true);
      }
    });
    _statusSyncTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final v = _vehicle;
      if (!mounted || v == null) return;
      final next = _computeSmoothedStatus(v);
      if (next != _smoothedStatusKey) {
        setState(() => _smoothedStatusKey = next);
      }
    });
    _load();
  }

  String _computeSmoothedStatus(VehicleRecord v) {
    if (_smoothedImei != v.imei) {
      _smoothedImei = v.imei;
      _statusSmoother = StatusSmoother();
    }
    final keyId = v.id > 0 ? v.id : v.imei.hashCode;
    return _statusSmoother.shownFor(
      keyId,
      v.statusKey,
      DateTime.now().millisecondsSinceEpoch,
      holdMs: 10000,
      instant: false,
      instantOnKeyTransitions: true,
    );
  }

  @override
  void dispose() {
    _statusSyncTimer?.cancel();
    _etaTimer?.cancel();
    _webWatchdog?.cancel();
    _stopLiveSync();
    super.dispose();
  }

  void _stopLiveSync() {
    _sseSub?.cancel();
    _sseSub = null;
    final client = _sseClient;
    _sseClient = null;
    if (client != null) {
      unawaited(client.close());
    }
    _liveRefresh?.dispose();
    _liveRefresh = null;
  }

  void _growLiveTrail(VehicleRecord vehicle) {
    if (vehicle.latitude == 0 && vehicle.longitude == 0) return;
    if (_liveTrailVehicleId != vehicle.id) {
      _liveTrail.clear();
      _historyTrail.clear();
      _liveTrailVehicleId = vehicle.id;
    }
    final next = LatLng(vehicle.latitude, vehicle.longitude);
    if (_liveTrail.isNotEmpty) {
      final meters =
          const Distance().as(LengthUnit.Meter, _liveTrail.last, next);
      if (meters > 500) {
        _liveTrail
          ..clear()
          ..add(next);
        return;
      }
      if (vehicle.speed < 4 && meters < 8) return;
      if (meters < 4) return;
    }
    _liveTrail.add(next);
    if (_liveTrail.length > _liveTrailMax) {
      _liveTrail.removeAt(0);
    }
  }

  Future<void> _loadRecentRoadTrail(VehicleRecord vehicle) async {
    if (vehicle.imei.isEmpty) return;
    try {
      final now = DateTime.now();
      final points = await _trackRepository.fetchTripHistoryTrail(
        imei: vehicle.imei,
        from: now.subtract(const Duration(minutes: 25)),
        to: now,
      );
      if (!mounted || _vehicle?.imei != vehicle.imei) return;
      final raw = points
          .map((e) => e.toLatLng())
          .where((p) => p.latitude != 0 || p.longitude != 0)
          .toList();
      if (raw.isEmpty) return;
      final trimmed = raw.length <= 200 ? raw : raw.sublist(raw.length - 200);
      List<LatLng> cleaned = trimmed;
      if (trimmed.length >= 3) {
        final mp = cleanGpsTrail(
          trimmed.map((p) => MotionPoint(p.latitude, p.longitude)).toList(),
        );
        cleaned = mp.map((p) => LatLng(p.lat, p.lng)).toList();
      }
      // Keep only the latest continuous run (<500 m steps).
      const d = Distance();
      var start = 0;
      for (var i = cleaned.length - 1; i > 0; i--) {
        if (d.as(LengthUnit.Meter, cleaned[i - 1], cleaned[i]) > 500) {
          start = i;
          break;
        }
      }
      final run = start == 0 ? cleaned : cleaned.sublist(start);
      if (!mounted) return;
      setState(() {
        _historyTrail
          ..clear()
          ..addAll(run);
      });
    } catch (_) {}
  }

  List<LatLng> _mergedTrailPoints() {
    if (_historyTrail.isEmpty) return _liveTrail;
    if (_liveTrail.isEmpty) return _historyTrail;
    const d = Distance();
    final out = List<LatLng>.of(_historyTrail);
    for (final pt in _liveTrail) {
      if (out.isEmpty) {
        out.add(pt);
        continue;
      }
      final step = d.as(LengthUnit.Meter, out.last, pt);
      if (step < 4) continue;
      if (step > 500) {
        out
          ..clear()
          ..add(pt);
        continue;
      }
      out.add(pt);
    }
    return out;
  }

  void _startLiveSync(VehicleRecord vehicle) {
    _liveRefresh ??= LifecycleRefresh(
      interval: const Duration(seconds: 5),
      onRefresh: _silentRefreshIfStale,
    )..start();

    if (_sseClient != null) {
      if (vehicle.userId > 0 && _sseClient!.userId != vehicle.userId) {
        _sseSub?.cancel();
        _sseSub = null;
        unawaited(_sseClient!.close());
        _sseClient = null;
      } else {
        _sseClient!.kick();
        return;
      }
    }
    if (vehicle.userId <= 0) return;
    _sseClient = SseClient(
      userId: vehicle.userId,
      sig: vehicle.settings?.sseSig ?? '',
    );
    _sseSub = _sseClient!.stream.listen(_onSseEvent);
    _sseClient!.connect();
  }

  void _onSseEvent(SseEvent event) {
    if (event.event != 'vehicle' || !mounted) return;
    final current = _vehicle;
    if (current == null) return;
    VehicleRecord incoming;
    try {
      incoming = VehicleRecord.fromJson(event.data);
    } catch (_) {
      return;
    }
    if (incoming.imei.isEmpty || incoming.imei != current.imei) return;
    final merged = current.mergeLiveFixFrom(incoming);
    if (identical(merged, current)) return;
    _lastLiveAt = DateTime.now();
    setState(() {
      _vehicle = merged;
      _smoothedStatusKey = _computeSmoothedStatus(merged);
      _growLiveTrail(merged);
    });
  }

  Future<void> _silentRefreshIfStale() async {
    final current = _vehicle;
    if (current == null || current.imei.isEmpty || !mounted) return;
    final last = _lastLiveAt;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 4)) {
      return;
    }
    try {
      final res = await _trackRepository.fetchVehicleTrack(current.imei);
      final incoming = res.data;
      if (!mounted || incoming == null || incoming.imei != current.imei) return;
      final updated = current.acceptsLiveFixFrom(incoming)
          ? incoming
          : incoming.withLiveFieldsFrom(current);
      _lastLiveAt = DateTime.now();
      setState(() {
        _vehicle = updated;
        _smoothedStatusKey = _computeSmoothedStatus(updated);
        _growLiveTrail(updated);
      });
      _startLiveSync(updated);
    } catch (_) {}
  }

  Future<void> _load() async {
    try {
      VehicleRecord? v;
      try {
        final result = await _vehicleRepository.fetchVehicles();
        v = result.data.isNotEmpty ? result.data.first : null;
      } on CachedFleetException catch (e) {
        v = e.model.data.isNotEmpty ? e.model.data.first : null;
      }
      if (!mounted) return;
      if (v != null && v.imei.isNotEmpty) {
        try {
          final trackRes = await _trackRepository.fetchVehicleTrack(v.imei);
          if (trackRes.data != null) {
            v = trackRes.data;
          }
        } catch (_) {}
      }
      if (!mounted) return;
      _lastLiveAt = DateTime.now();
      setState(() {
        _vehicle = v;
        if (v != null) {
          _smoothedStatusKey = _computeSmoothedStatus(v);
          _growLiveTrail(v);
        }
        _loading = false;
      });
      if (v == null) return;

      final mapMode =
          (v.settings?.mobileMapMode ?? 'native').trim().toLowerCase();
      final useNativeMode = mapMode != 'url';
      final String url =
          v.primaryMapUrl.isNotEmpty ? v.primaryMapUrl : v.googleTrackingUrl;
      final Uri? parsed =
          (!useNativeMode && url.isNotEmpty) ? Uri.tryParse(url) : null;
      if (parsed == null) {
        _startLiveSync(v);
        _ensureMyStopLoaded(v);
        unawaited(_loadRecentRoadTrail(v));
        return;
      }

      _webWatchdog?.cancel();
      final controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(const Color(0xFF0F172A))
        ..setNavigationDelegate(
          NavigationDelegate(
            onPageStarted: (_) {
              if (mounted) setState(() => _webLoading = true);
            },
            onPageFinished: (_) {
              _webWatchdog?.cancel();
              if (mounted) setState(() => _webLoading = false);
            },
            onWebResourceError: (error) {
              if (error.isForMainFrame != false) {
                _fallbackToNativeMap();
              } else if (mounted) {
                setState(() => _webLoading = false);
              }
            },
            onHttpError: (error) {
              final status = error.response?.statusCode ?? 0;
              if (status >= 500) {
                _fallbackToNativeMap();
              }
            },
          ),
        )
        ..loadRequest(parsed);
      _webWatchdog = Timer(const Duration(seconds: 14), () {
        if (mounted && _webLoading && _vehicle != null) {
          _fallbackToNativeMap();
        }
      });
      if (!mounted) return;
      setState(() {
        _webController = controller;
        _webUrl = parsed.toString();
        _forceNativeFallback = false;
      });
      _startLiveSync(v);
      _ensureMyStopLoaded(v);
      unawaited(_loadRecentRoadTrail(v));
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  void _fallbackToNativeMap() {
    _webWatchdog?.cancel();
    if (!mounted) return;
    setState(() {
      _webLoading = false;
      _webController = null;
      _webUrl = null;
      _forceNativeFallback = true;
    });
  }

  Future<void> _ensureMyStopLoaded(VehicleRecord vehicle) async {
    if (vehicle.imei.isEmpty) return;
    unawaited(_loadDayTimeline(vehicle));
    try {
      final bundle = await _trackRepository.fetchRouteStopsBundle(vehicle.imei);
      final savedId = await LocalStorage.readValue('my_stop_${vehicle.id}');
      final savedAlert =
          await LocalStorage.readValue('my_stop_alert_${vehicle.id}');
      final savedLead =
          await LocalStorage.readValue('my_stop_lead_m_${vehicle.id}');
      final dismissRaw =
          await LocalStorage.readValue('home_pin_dismiss_${vehicle.id}');
      final snoozeRaw =
          await LocalStorage.readValue('home_pin_snooze_${vehicle.id}');
      if (!mounted) return;
      final resolvedStopId = int.tryParse(savedId ?? '');
      final parentPin = bundle.stops.where((s) => s.isParentPin).firstOrNull;
      int? validStopId = (resolvedStopId != null &&
              bundle.stops.any((s) => s.id == resolvedStopId))
          ? resolvedStopId
          : null;
      if (validStopId == null && savedId == null && parentPin != null) {
        validStopId = parentPin.id;
        await LocalStorage.setValue('my_stop_${vehicle.id}', '${parentPin.id}');
      }
      final hasParentPin = parentPin != null;
      final dismissCount = int.tryParse(dismissRaw ?? '') ?? 0;
      final snoozeUntilMs = int.tryParse(snoozeRaw ?? '') ?? 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final shouldPrompt = validStopId == null &&
          !hasParentPin &&
          dismissCount < 2 &&
          nowMs >= snoozeUntilMs;

      setState(() {
        _routeStops = bundle.stops;
        _activeDelay = bundle.activeDelay;
        _mySkips = bundle.mySkips;
        _myStopId = validStopId;
        _myStopAlert = savedAlert == '1' && validStopId != null;
        _myStopLeadMetres = int.tryParse(savedLead ?? '') ?? 0;
        _pinDismissCount = dismissCount;
        _showPinPrompt = shouldPrompt;
      });
      _restartEtaPolling();
    } catch (_) {}
  }

  Future<void> _dismissPinPrompt({bool permanent = false}) async {
    final vid = _vehicle?.id ?? 0;
    final nextCount = permanent ? 2 : _pinDismissCount + 1;
    final snoozeUntil = DateTime.now()
        .add(const Duration(days: 7))
        .millisecondsSinceEpoch;
    if (mounted) {
      setState(() {
        _showPinPrompt = false;
        _pinDismissCount = nextCount;
      });
    }
    if (vid > 0) {
      await LocalStorage.setValue('home_pin_dismiss_$vid', '$nextCount');
      await LocalStorage.setValue('home_pin_snooze_$vid', '$snoozeUntil');
    }
  }

  Future<void> _pinCurrentLocation(VehicleRecord vehicle) async {
    if (_pinningCurrentLoc) return;
    setState(() => _pinningCurrentLoc = true);
    final strings = AppStrings.of(context);
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(strings.t('gps_disabled_hint'))),
          );
        }
        return;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(strings.t('gps_denied_hint'))),
          );
        }
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      );
      final savedPin = await _trackRepository.saveParentPin(
        imei: vehicle.imei,
        latitude: pos.latitude,
        longitude: pos.longitude,
        name: 'My Home',
      );
      if (!mounted) return;
      setState(() {
        _routeStops = <RouteStop>[
          ..._routeStops.where((s) => !s.isParentPin),
          savedPin,
        ];
        _showPinPrompt = false;
      });
      await _saveMyStop(vehicle, savedPin.id, true, 0);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(strings.t('pin_saved_current'))),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
        );
      }
    } finally {
      if (mounted) setState(() => _pinningCurrentLoc = false);
    }
  }

  Future<List<TimelineEvent>> _loadDayTimeline(VehicleRecord vehicle) async {
    if (vehicle.imei.isEmpty) return const <TimelineEvent>[];
    try {
      final events = await _trackRepository.fetchDayTimeline(
        vehicleId: vehicle.id,
        imei: vehicle.imei,
      );
      if (mounted) setState(() => _timeline = events);
      return events;
    } catch (_) {
      return const <TimelineEvent>[];
    }
  }

  void _restartEtaPolling() {
    _etaTimer?.cancel();
    _etaTimer = null;
    if (_vehicle?.imei.isEmpty ?? true) {
      if (mounted) setState(() => _stopEta = null);
      return;
    }
    if (_myStopId != null) {
      _refreshStopEta();
    } else if (mounted) {
      setState(() => _stopEta = null);
    }
    _etaTimer = Timer.periodic(
      const Duration(seconds: 45),
      (_) {
        _refreshStopEta();
        _refreshDelayAndSkips();
      },
    );
  }

  TimelineEvent? _latestHomePinHalt(RouteStop? chosenStop) {
    if (chosenStop == null || _timeline.isEmpty) return null;
    const dist = Distance();
    for (var i = _timeline.length - 1; i >= 0; i--) {
      final ev = _timeline[i];
      if (ev.type != 'brief_stop' && ev.type != 'stop') continue;
      final nearCoords = ev.latitude != null &&
          ev.longitude != null &&
          dist.as(
                LengthUnit.Meter,
                LatLng(chosenStop.latitude, chosenStop.longitude),
                LatLng(ev.latitude!, ev.longitude!),
              ) <=
              220;
      final sameName = ev.stopName.isNotEmpty &&
          ev.stopName.toLowerCase() == chosenStop.name.toLowerCase();
      if (nearCoords || sameName) {
        return ev;
      }
    }
    return null;
  }

  Future<void> _refreshDelayAndSkips() async {
    final imei = _vehicle?.imei ?? '';
    if (imei.isEmpty || !mounted) return;
    try {
      final bundle = await _trackRepository.fetchRouteStopsBundle(imei);
      if (!mounted) return;
      setState(() {
        _routeStops = bundle.stops;
        _activeDelay = bundle.activeDelay;
        _mySkips = bundle.mySkips;
      });
    } catch (_) {}
  }

  Future<void> _refreshStopEta() async {
    final stopId = _myStopId;
    final imei = _vehicle?.imei ?? '';
    if (stopId == null || imei.isEmpty || !mounted) return;
    try {
      final eta = await _trackRepository.fetchStopEta(imei, stopId);
      if (!mounted || _myStopId != stopId) return;
      setState(() => _stopEta = eta);
    } catch (_) {}
  }

  Future<void> _saveMyStop(
    VehicleRecord vehicle,
    int? stopId,
    bool alert,
    int leadMetres,
  ) async {
    final previousStop = _myStopId;
    final previousAlert = _myStopAlert;
    final previousLead = _myStopLeadMetres;

    setState(() {
      _myStopId = stopId;
      _myStopAlert = stopId != null && alert;
      _myStopLeadMetres = stopId != null && alert ? leadMetres : 0;
      _stopEta = null;
    });
    await LocalStorage.setValue(
        'my_stop_${vehicle.id}', stopId?.toString() ?? '');
    await LocalStorage.setValue(
        'my_stop_alert_${vehicle.id}', (stopId != null && alert) ? '1' : '0');
    await LocalStorage.setValue(
        'my_stop_lead_m_${vehicle.id}', _myStopLeadMetres.toString());
    _restartEtaPolling();

    try {
      if (previousStop != null &&
          previousAlert &&
          (stopId != previousStop || !alert)) {
        await _trackRepository.setStopAlert(
          imei: vehicle.imei,
          stopId: previousStop,
          enable: false,
        );
      }
      if (stopId != null && alert) {
        await _trackRepository.setStopAlert(
          imei: vehicle.imei,
          stopId: stopId,
          enable: true,
          leadMetres: leadMetres,
        );
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _myStopAlert = previousAlert && previousStop == stopId;
        _myStopLeadMetres = previousLead;
      });
      await LocalStorage.setValue(
          'my_stop_alert_${vehicle.id}', _myStopAlert ? '1' : '0');
      await LocalStorage.setValue(
          'my_stop_lead_m_${vehicle.id}', _myStopLeadMetres.toString());
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppStrings.of(context)
                .tf('stop_alert_failed', <String, String>{'error': error.toString()}),
          ),
        ),
      );
    }
  }

  Future<void> _showMyStopPicker(VehicleRecord vehicle) async {
    final res = await showMyStopSheet(
      context: context,
      vehicle: vehicle,
      routeStops: _routeStops,
      repository: _trackRepository,
      currentStopId: _myStopId,
      currentAlertEnabled: _myStopAlert,
      currentLeadMetres: _myStopLeadMetres,
      currentSkips: _mySkips,
    );
    if (!mounted || res == null) return;
    setState(() {
      if (res.updatedStops != null) _routeStops = res.updatedStops!;
      if (res.updatedSkips != null) _mySkips = res.updatedSkips!;
    });
    if (res.saved) {
      if (mounted && _showPinPrompt) {
        setState(() => _showPinPrompt = false);
      }
      await _saveMyStop(
        vehicle,
        res.stopId,
        res.alertEnabled,
        res.leadMetres,
      );
    }
  }

  Future<void> _openProfile() async {
    HapticFeedback.selectionClick();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const ProfileScreen(isStudent: true),
      ),
    );
  }

  Future<void> _confirmAndLogout() async {
    if (_loggingOut) return;
    final strings = AppStrings.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogCtx) => AlertDialog(
            backgroundColor: Theme.of(context).cardTheme.color ??
                (isDark ? AppTheme.darkSurface : Colors.white),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            title: Text(
              strings.t('logout'),
              style: _parentDisplay(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: isDark ? Colors.white : const Color(0xFF0F172A),
              ),
            ),
            content: Text(
              'Are you sure you want to sign out of bus tracking?',
              style: _parentBody(
                fontSize: 13.5,
                fontWeight: FontWeight.w400,
                height: 1.4,
                color: isDark ? Colors.white70 : const Color(0xFF475569),
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx, false),
                child: Text(
                  strings.t('cancel'),
                  style: _parentBody(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: const Color(0xFF64748B),
                  ),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.red,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () => Navigator.pop(dialogCtx, true),
                child: Text(
                  strings.t('logout'),
                  style: _parentDisplay(
                    fontSize: 13.2,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;
    await _logout();
  }

  Future<void> _logout() async {
    if (_loggingOut) return;
    _loggingOut = true;
    _etaTimer?.cancel();
    _stopLiveSync();
    final vehicleCubit = context.read<VehicleCubit>();
    final trackCubit = context.read<SingleTrackCubit>();
    final homeCubit = context.read<HomeCubit>();
    final alertsCubit = context.read<AlertsCubit>();
    final profileCubit = context.read<ProfileCubit>();
    final authCubit = context.read<AuthCubit>();
    await vehicleCubit.reset();
    await trackCubit.reset();
    homeCubit.reset();
    alertsCubit.reset();
    profileCubit.reset();
    await authCubit.signOut();
    if (!mounted) return;
    Navigator.popUntil(context, (route) => route.isFirst);
    Navigator.pushReplacementNamed(context, LoginScreen.routeName);
  }

  void _recenterMap() {
    HapticFeedback.selectionClick();
    if (_webController != null && !_forceNativeFallback) {
      _webController?.runJavaScript(
        'if (typeof recenterOnVehicle === "function") recenterOnVehicle();',
      );
      return;
    }
    setState(() => _recenterTick++);
  }

  Future<void> _toggleTraffic() async {
    HapticFeedback.selectionClick();
    final next = !_trafficOn;
    setState(() => _trafficOn = next);
    await LocalStorage.setValue('map_traffic_on', next ? '1' : '0');
    if (_webController != null && !_forceNativeFallback) {
      _webController?.runJavaScript(
        'if (typeof toggleTraffic === "function") toggleTraffic(document.getElementById("trafficBtn"));',
      );
    }
  }

  void _shareLiveBus(
    VehicleRecord veh,
    SchoolGateStatus? gateStatus,
    RouteProgress? progress,
    double busLat,
    double busLng,
  ) {
    final strings = AppStrings.of(context);
    final parts = <String>['Bus: ${veh.displayName}'];
    if (gateStatus?.hasBadge == true) {
      if (gateStatus!.state == SchoolGateState.atSchool) {
        parts.add('Status: ${strings.t('at_school_badge')}');
      } else if (gateStatus.state == SchoolGateState.afternoonTrip) {
        parts.add('Status: ${strings.t('afternoon_trip_badge')}');
      } else if (gateStatus.state == SchoolGateState.morningTrip) {
        parts.add('Status: ${strings.t('morning_trip_badge')}');
      }
    } else {
      parts.add('Status: ${veh.statusLabel}');
    }
    if (progress?.stopsAway != null) {
      parts.add(
        progress!.stopsAway == 0
            ? strings.t('bus_at_your_stop')
            : '${progress.stopsAway} stop(s) away',
      );
    }
    parts.add(
      'Speed: ${veh.speed.round()} km/h (Today: ${veh.todayKm.toStringAsFixed(1)} km)',
    );
    if (_activeDelay != null) {
      parts.add('Delay Notice: ${_activeDelay!.delayMinutes} min');
    }
    if (busLat != 0 || busLng != 0) {
      parts.add('Live Pin: https://maps.google.com/?q=$busLat,$busLng');
    }
    Share.share(parts.join('\n'));
  }

  Color _statusAccentForKey(String key) {
    switch (key) {
      case 'moving':
        return const Color(0xFF3AA640);
      case 'idle':
        return const Color(0xFFE58A00);
      case 'stopped':
        return const Color(0xFFDC2626);
      default:
        return const Color(0xFF64748B);
    }
  }

  String _parentStatusLabel(String key, SchoolGateStatus? gate, AppStrings s) {
    if (gate?.hasBadge == true && gate!.state == SchoolGateState.atSchool) {
      return s.t('at_school_badge');
    }
    switch (key) {
      case 'moving':
        return s.t('status_moving');
      case 'idle':
        return s.t('status_idle');
      case 'stopped':
        return 'Parked';
      default:
        return s.t('filter_offline');
    }
  }

  Widget _buildMapActionButtons() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = Theme.of(context).cardTheme.color ??
        (isDark ? AppTheme.darkSurface : Colors.white);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Material(
          color: cardBg,
          shape: const CircleBorder(),
          elevation: 4,
          shadowColor: Colors.black26,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: _recenterMap,
            child: const Tooltip(
              message: 'Re-center on bus',
              child: Padding(
                padding: EdgeInsets.all(10.5),
                child: Icon(
                  Icons.my_location_rounded,
                  color: AppTheme.primaryBlue,
                  size: 20,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Material(
          color: _trafficOn ? const Color(0xFF47B04B) : cardBg,
          shape: const CircleBorder(),
          elevation: 4,
          shadowColor: Colors.black26,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: _toggleTraffic,
            child: Tooltip(
              message: 'Live traffic',
              child: Padding(
                padding: const EdgeInsets.all(10.5),
                child: Icon(
                  Icons.traffic_rounded,
                  color: _trafficOn ? Colors.white : onSurface,
                  size: 20,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildLiveTelemetryPill(
    VehicleRecord vehicle,
    RouteProgress? progress,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isOffline = vehicle.isLiveStale;
    final speedKmh = vehicle.speed.round();
    final isMoving = vehicle.isMoving && speedKmh > 0;
    final String speedLabel = isOffline
        ? 'Offline'
        : (isMoving ? '$speedKmh km/h' : (vehicle.isIdle ? 'Idle' : 'Parked'));
    final Color dotColor = isOffline
        ? Colors.grey
        : (isMoving
            ? const Color(0xFF3AA640)
            : (vehicle.isIdle ? const Color(0xFFE58A00) : Colors.redAccent));

    String distLabel = '';
    if (progress?.stopsAway == 0) {
      distLabel = 'At stop';
    } else if (progress?.distanceToTargetM != null &&
        progress!.distanceToTargetM! > 0) {
      distLabel = '${formatDistanceCompact(progress.distanceToTargetM!)} away';
    }

    final ago = vehicle.lastUpdateLabel;

    return Material(
      color: (Theme.of(context).cardTheme.color ??
              (isDark ? AppTheme.darkSurface : Colors.white))
          .withValues(alpha: 0.96),
      borderRadius: BorderRadius.circular(14),
      elevation: 3,
      shadowColor: Colors.black26,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10.5, vertical: 6.5),
        child: Wrap(
          spacing: 8,
          runSpacing: 3,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: dotColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 5.5),
                Flexible(
                  child: Text(
                    speedLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _parentDisplay(
                      fontSize: 11.8,
                      fontWeight: FontWeight.w700,
                      color: Theme.of(context).colorScheme.onSurface,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            if (distLabel.isNotEmpty)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const Icon(
                    LucideIcons.navigation,
                    size: 11,
                    color: AppTheme.primaryBlue,
                  ),
                  const SizedBox(width: 3.5),
                  Flexible(
                    child: Text(
                      distLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _parentDisplay(
                        fontSize: 11.2,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.primaryBlue,
                      ),
                    ),
                  ),
                ],
              ),
            if (ago.isNotEmpty && ago != '—')
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    LucideIcons.clock3,
                    size: 11,
                    color: Colors.grey.shade600,
                  ),
                  const SizedBox(width: 3.5),
                  Flexible(
                    child: Text(
                      ago,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _parentBody(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildMap(String unifiedStatus) {
    if (!_forceNativeFallback && _webController != null) {
      return ResilientWebView(
        key: ValueKey<String>('student_wv_${_webUrl ?? ''}'),
        controller: _webController!,
        isLoading: _webLoading,
        url: _webUrl ?? '',
        onBlankDetected: () {
          if (_webUrl != null && _webUrl!.isNotEmpty) {
            _webController?.loadRequest(Uri.parse(_webUrl!));
          }
        },
      );
    }
    if (_loading && _vehicle == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_vehicle != null) {
      final stops = <MapStopPin>[
        for (final st in _routeStops)
          MapStopPin(
            st.latitude,
            st.longitude,
            st.seq > 0 ? '${st.seq}. ${st.name}' : st.name,
          ),
      ];
      final trail = _mergedTrailPoints();
      return GoogleFleetMap(
        key: ValueKey<int>(_vehicle!.id),
        vehicles: <VehicleRecord>[_vehicle!],
        followVehicleId: _vehicle!.id,
        followedStatusOverride: unifiedStatus,
        recenterTick: _recenterTick,
        showDefaultControls: false,
        trafficEnabledOverride: _trafficOn,
        trailPoints:
            trail.map((p) => gmaps.LatLng(p.latitude, p.longitude)).toList(),
        stops: stops,
        bottomInset: 118,
        onVehicleTap: (_) {},
      );
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          'No vehicle assigned yet.\nThe tracking map will appear once your school bus is linked.',
          textAlign: TextAlign.center,
          style: _parentBody(fontSize: 14, color: const Color(0xFF64748B)),
        ),
      ),
    );
  }

  Widget _buildMyStopControl(VehicleRecord vehicle) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = Theme.of(context).cardTheme.color ??
        (isDark ? AppTheme.darkSurface : Colors.white);
    final RouteStop? chosen = _myStopId == null
        ? null
        : _routeStops.where((s) => s.id == _myStopId).firstOrNull;

    if (chosen == null) {
      return Material(
        color: cardBg,
        borderRadius: BorderRadius.circular(999),
        elevation: 4,
        shadowColor: Colors.black26,
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: () => _showMyStopPicker(vehicle),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 98),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8.5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const Icon(
                    LucideIcons.mapPin,
                    color: Color(0xFF3AA640),
                    size: 15,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      'My Stop',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _parentDisplay(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: isDark ? Colors.white : const Color(0xFF0F172A),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final isSkipped =
        _myStopId != null && _mySkips.any((s) => s.stopId == _myStopId);

    String etaBig;
    String etaSmall;
    if (isSkipped) {
      etaBig = AppStrings.of(context).t('skipped_today_badge');
      etaSmall = chosen.displayName;
    } else if (_stopEta?.hasEta == true) {
      final min = _stopEta!.etaMinutes!;
      etaBig = min <= 1 ? 'Now' : '$min min';
      etaSmall = chosen.displayName;
    } else if (_stopEta != null && _stopEta!.reason == 'no_position') {
      etaBig = '—';
      etaSmall = 'Bus offline';
    } else if (_stopEta != null) {
      etaBig = '—';
      etaSmall = chosen.displayName;
    } else {
      etaBig = '…';
      etaSmall = chosen.displayName;
    }

    return Material(
      color: cardBg,
      borderRadius: BorderRadius.circular(16),
      elevation: 4,
      shadowColor: Colors.black26,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _showMyStopPicker(vehicle),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 136),
          padding: const EdgeInsets.fromLTRB(11, 9, 11, 9),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const Icon(
                    LucideIcons.mapPin,
                    color: Color(0xFF3AA640),
                    size: 14.5,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      etaBig,
                      maxLines: 1,
                      style: _parentDisplay(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: _stopEta?.hasEta == true
                            ? const Color(0xFF2E9D38)
                            : Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Icon(
                    _myStopAlert ? LucideIcons.bellRing : LucideIcons.bellOff,
                    size: 13,
                    color: _myStopAlert
                        ? const Color(0xFF3AA640)
                        : Colors.grey.shade400,
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                etaSmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _parentBody(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w500,
                  color: Colors.grey.shade600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildExecutiveTopBar(
    VehicleRecord? veh,
    String unifiedStatus,
    SchoolGateStatus? gateStatus,
    EdgeInsets mediaPad,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final strings = AppStrings.of(context);
    final surface = Theme.of(context).cardTheme.color ??
        (isDark ? AppTheme.darkSurface : Colors.white);
    final titleColor = isDark ? Colors.white : const Color(0xFF0F172A);
    final subColor = isDark ? Colors.white60 : const Color(0xFF64748B);
    final statusCol = veh != null
        ? _statusAccentForKey(unifiedStatus)
        : AppTheme.primaryBlue;

    final String regTitle = veh?.registrationNumber.trim().isNotEmpty == true
        ? veh!.registrationNumber.trim()
        : (veh?.displayName ?? 'Live School Bus');
    final String rawName = veh?.name.trim() ?? '';
    final bool hasDistinctName = rawName.isNotEmpty &&
        rawName.toLowerCase() != regTitle.toLowerCase();

    return Container(
      padding: EdgeInsets.fromLTRB(14, mediaPad.top + 10, 12, 12),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: const BorderRadius.only(
          bottomLeft: Radius.circular(20),
          bottomRight: Radius.circular(20),
        ),
        border: Border(
          bottom: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.08)
                : const Color(0xFFE5ECF4),
          ),
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: const Color(0xFF0F172A).withValues(alpha: 0.08),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 42,
            height: 42,
            padding: const EdgeInsets.all(5.5),
            decoration: BoxDecoration(
              color: statusCol.withValues(alpha: isDark ? 0.16 : 0.09),
              borderRadius: BorderRadius.circular(13),
              border: Border.all(
                color: statusCol.withValues(alpha: 0.28),
              ),
            ),
            child: veh != null &&
                    veh.statusIconUrlFor(unifiedStatus).isNotEmpty
                ? CachedNetworkImage(
                    imageUrl: veh.statusIconUrlFor(unifiedStatus),
                    fit: BoxFit.contain,
                    placeholder: (c, u) =>
                        Icon(LucideIcons.bus, size: 20, color: statusCol),
                    errorWidget: (c, u, e) =>
                        Icon(LucideIcons.bus, size: 20, color: statusCol),
                  )
                : Icon(LucideIcons.bus, size: 20, color: statusCol),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  regTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _parentDisplay(
                    fontWeight: FontWeight.w700,
                    fontSize: 15.5,
                    letterSpacing: -0.2,
                    color: titleColor,
                  ),
                ),
                if (veh != null) ...<Widget>[
                  const SizedBox(height: 2.5),
                  Row(
                    children: <Widget>[
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: statusCol,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          hasDistinctName
                              ? '${_parentStatusLabel(unifiedStatus, gateStatus, strings)}  ·  $rawName'
                              : _parentStatusLabel(
                                  unifiedStatus,
                                  gateStatus,
                                  strings,
                                ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _parentBody(
                            fontSize: 11.8,
                            fontWeight: FontWeight.w600,
                            color: hasDistinctName ? subColor : statusCol,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 6),
          _buildHeaderIconBtn(
            icon: LucideIcons.settings,
            tooltip: 'Settings',
            isDark: isDark,
            color: isDark ? Colors.white : AppTheme.primaryBlue,
            bg: isDark
                ? Colors.white.withValues(alpha: 0.07)
                : const Color(0xFFF3F6FA),
            onTap: _openProfile,
          ),
          const SizedBox(width: 7),
          _buildHeaderIconBtn(
            icon: LucideIcons.logOut,
            tooltip: 'Logout',
            isDark: isDark,
            color: const Color(0xFFDC2626),
            bg: const Color(0xFFDC2626).withValues(alpha: isDark ? 0.16 : 0.08),
            onTap: _confirmAndLogout,
          ),
        ],
      ),
    );
  }

  Widget _buildHeaderIconBtn({
    required IconData icon,
    required String tooltip,
    required bool isDark,
    required Color color,
    required Color bg,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(11),
        child: InkWell(
          borderRadius: BorderRadius.circular(11),
          onTap: onTap,
          child: SizedBox(
            width: 37,
            height: 37,
            child: Icon(icon, size: 17.5, color: color),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomParentDock({
    required VehicleRecord veh,
    required RouteStop? chosenStop,
    required SchoolGateStatus? gateStatus,
    required RouteProgress? progress,
    required double busLat,
    required double busLng,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final strings = AppStrings.of(context);
    final cardBg = Theme.of(context).cardTheme.color ??
        (isDark ? AppTheme.darkSurface : Colors.white);
    final hasCoords = veh.latitude != 0 || veh.longitude != 0;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
      decoration: BoxDecoration(
        color: cardBg.withValues(alpha: 0.97),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : const Color(0xFFE4EBF3),
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: const Color(0xFF0F172A).withValues(alpha: 0.12),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (hasCoords) ...<Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Container(
                  width: 24,
                  height: 24,
                  margin: const EdgeInsets.only(top: 1),
                  decoration: BoxDecoration(
                    color: AppTheme.primaryBlue.withValues(
                      alpha: isDark ? 0.22 : 0.09,
                    ),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: const Icon(
                    LucideIcons.mapPin,
                    size: 13,
                    color: AppTheme.primaryBlue,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: LiveAddressText(
                      latitude: veh.latitude,
                      longitude: veh.longitude,
                      initialAddress: veh.cachedAddress,
                      maxLines: 2,
                      style: _parentBody(
                        fontSize: 12.4,
                        fontWeight: FontWeight.w500,
                        height: 1.35,
                        letterSpacing: -0.05,
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.90)
                            : const Color(0xFF1E293B),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
          ],
          Row(
            children: <Widget>[
              Expanded(
                child: _buildDockActionButton(
                  icon: LucideIcons.calendarClock,
                  label: strings.t('today_journey'),
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: <Color>[
                      Color(0xFF0F2C4C),
                      Color(0xFF1E4976),
                      AppTheme.primaryBlue,
                    ],
                  ),
                  fg: Colors.white,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    showTodayJourneyDrawer(
                      context: context,
                      vehicle: veh,
                      events: _timeline,
                      highlightStopName: chosenStop?.name,
                      onRefresh: () => _loadDayTimeline(veh),
                      onLoadStopVisits: () =>
                          _trackRepository.fetchStopVisitReport(imei: veh.imei),
                    );
                  },
                ),
              ),
              if (veh.allowHistory == 1) ...<Widget>[
                const SizedBox(width: 7),
                Expanded(
                  child: _buildDockActionButton(
                    icon: Icons.route_rounded,
                    label: strings.t('today_path'),
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: <Color>[
                        Color(0xFF5CC25F),
                        Color(0xFF47B04B),
                        Color(0xFF3A9E3E),
                      ],
                    ),
                    fg: Colors.white,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => TripReplayScreen(
                            initialVehicle: veh,
                            autoPlay: true,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
              const SizedBox(width: 7),
              Expanded(
                child: _buildDockActionButton(
                  icon: LucideIcons.share2,
                  label: strings.t('share_live_bus'),
                  bg: isDark
                      ? Colors.white.withValues(alpha: 0.08)
                      : const Color(0xFFF3F6FA),
                  borderColor: isDark
                      ? Colors.white.withValues(alpha: 0.14)
                      : AppTheme.primaryBlue.withValues(alpha: 0.18),
                  fg: isDark ? Colors.white : const Color(0xFF163A63),
                  onTap: () => _shareLiveBus(
                    veh,
                    gateStatus,
                    progress,
                    busLat,
                    busLng,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDockActionButton({
    required IconData icon,
    required String label,
    required Color fg,
    required VoidCallback onTap,
    Gradient? gradient,
    Color? bg,
    Color? borderColor,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            gradient: gradient,
            color: gradient == null ? bg : null,
            borderRadius: BorderRadius.circular(12),
            border: borderColor != null ? Border.all(color: borderColor) : null,
          ),
          alignment: Alignment.center,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(icon, size: 14.5, color: fg),
                const SizedBox(width: 5.5),
                Text(
                  label,
                  maxLines: 1,
                  style: _parentDisplay(
                    fontSize: 11.8,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final RouteStop? chosenStop = _myStopId == null
        ? null
        : _routeStops.where((s) => s.id == _myStopId).firstOrNull;
    final double busLat = (_stopEta?.hasBusPosition == true)
        ? _stopEta!.busLat
        : (_vehicle?.latitude ?? 0);
    final double busLng = (_stopEta?.hasBusPosition == true)
        ? _stopEta!.busLng
        : (_vehicle?.longitude ?? 0);
    final RouteProgress? progress = _vehicle != null
        ? RouteProgress.compute(
            stops: _routeStops,
            busLat: busLat,
            busLng: busLng,
            chosenStop: chosenStop,
          )
        : null;
    final SchoolGateStatus? gateStatus = _vehicle != null
        ? SchoolGateStatus.evaluate(
            vehicle: _vehicle!,
            stops: _routeStops,
            busLat: busLat,
            busLng: busLng,
          )
        : null;

    final String unifiedStatus = _vehicle != null
        ? (_smoothedStatusKey.isNotEmpty
            ? _smoothedStatusKey
            : _computeSmoothedStatus(_vehicle!))
        : 'offline';

    final mediaPad = MediaQuery.paddingOf(context);
    final TimelineEvent? halt =
        (_vehicle != null && !_showPinPrompt && !_dismissedHaltProof)
            ? _latestHomePinHalt(chosenStop)
            : null;
    final strings = AppStrings.of(context);
    final haltDurSec = halt?.dwellSeconds ?? 0;
    final haltDurTxt = haltDurSec >= 60
        ? '${haltDurSec ~/ 60}m ${haltDurSec % 60}s'
        : (haltDurSec > 0 ? '${haltDurSec}s' : 'briefly');
    final double bannerBottomOffset = mediaPad.bottom +
        ((_vehicle != null &&
                (_vehicle!.latitude != 0 || _vehicle!.longitude != 0))
            ? 126
            : 80);

    return Scaffold(
      body: Stack(
        children: <Widget>[
          Positioned.fill(
            child: RepaintBoundary(child: _buildMap(unifiedStatus)),
          ),
          Positioned(
            left: 12,
            right: 12,
            top: mediaPad.top + 82,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (_activeDelay != null) ...<Widget>[
                  BusDelayAlertBanner(
                    delay: _activeDelay!,
                    compact: true,
                  ),
                  const SizedBox(height: 8),
                ],
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (progress != null &&
                              (_routeStops.isNotEmpty ||
                                  chosenStop != null ||
                                  (gateStatus?.hasBadge ?? false))) ...<Widget>[
                            Align(
                              alignment: Alignment.topLeft,
                              child: RouteProgressPill(
                                progress: progress,
                                gateStatus: gateStatus,
                                compact: true,
                              ),
                            ),
                            if (_vehicle != null) const SizedBox(height: 6),
                          ],
                          if (_vehicle != null)
                            Align(
                              alignment: Alignment.topLeft,
                              child:
                                  _buildLiveTelemetryPill(_vehicle!, progress),
                            ),
                        ],
                      ),
                    ),
                    if (_vehicle != null) ...<Widget>[
                      const SizedBox(width: 8),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: <Widget>[
                          _buildMyStopControl(_vehicle!),
                          const SizedBox(height: 10),
                          _buildMapActionButtons(),
                        ],
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),

          // Docked Bottom Bus Location + Actions Card
          if (_vehicle != null)
            Positioned(
              left: 12,
              right: 12,
              bottom: mediaPad.bottom + 12,
              child: _buildBottomParentDock(
                veh: _vehicle!,
                chosenStop: chosenStop,
                gateStatus: gateStatus,
                progress: progress,
                busLat: busLat,
                busLng: busLng,
              ),
            ),

          // Auto pickup/drop proof card when the bus halted near parent's Home Pin.
          if (halt != null)
            Positioned(
              left: 12,
              right: 12,
              bottom: bannerBottomOffset,
              child: Material(
                color: const Color(0xFFECFDF5),
                borderRadius: BorderRadius.circular(16),
                elevation: 4,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: AppTheme.primaryGreen.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      const Icon(
                        Icons.check_circle_rounded,
                        color: AppTheme.primaryGreen,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text(
                              strings.t('home_pin_halt_title'),
                              style: _parentDisplay(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: const Color(0xFF065F46),
                              ),
                            ),
                            Text(
                              strings.tf('home_pin_halt_sub', <String, String>{
                                'dur': haltDurTxt,
                                'time': halt.time,
                              }),
                              style: _parentBody(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                                color: const Color(0xFF047857),
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.close,
                          size: 17,
                          color: Color(0xFF047857),
                        ),
                        onPressed: () =>
                            setState(() => _dismissedHaltProof = true),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // Gentle, snoozeable Home Pin onboarding prompt for unpinned parents.
          if (_vehicle != null && _showPinPrompt)
            Positioned(
              left: 12,
              right: 12,
              bottom: bannerBottomOffset,
              child: Material(
                color: Theme.of(context).cardTheme.color ?? Colors.white,
                borderRadius: BorderRadius.circular(18),
                elevation: 6,
                shadowColor: Colors.black38,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Container(
                            padding: const EdgeInsets.all(7),
                            decoration: BoxDecoration(
                              color: const Color(0xFF47B04B)
                                  .withValues(alpha: 0.12),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              LucideIcons.home,
                              size: 16,
                              color: Color(0xFF3AA640),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              strings.t('pin_prompt_title'),
                              style: _parentDisplay(
                                fontWeight: FontWeight.w700,
                                fontSize: 13.5,
                              ),
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () => _dismissPinPrompt(),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        strings.t('pin_prompt_body_voice'),
                        style: _parentBody(
                          fontSize: 12,
                          fontWeight: FontWeight.w400,
                          color: Colors.grey.shade600,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: ElevatedButton.icon(
                              icon: _pinningCurrentLoc
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(
                                      LucideIcons.locateFixed,
                                      size: 15,
                                    ),
                              label: Text(
                                strings.t('use_current_location'),
                                overflow: TextOverflow.ellipsis,
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF47B04B),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                                textStyle: _parentDisplay(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              onPressed: _pinningCurrentLoc
                                  ? null
                                  : () => _pinCurrentLocation(_vehicle!),
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              textStyle: _parentDisplay(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            onPressed: _pinningCurrentLoc
                                ? null
                                : () {
                                    setState(() => _showPinPrompt = false);
                                    _showMyStopPicker(_vehicle!);
                                  },
                            child: Text(strings.t('pick_on_map')),
                          ),
                        ],
                      ),
                      if (_pinDismissCount >= 1)
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                            ),
                            onPressed: () =>
                                _dismissPinPrompt(permanent: true),
                            child: Text(
                              strings.t('dont_ask_again'),
                              style: _parentBody(
                                fontSize: 11.5,
                                color: Colors.grey.shade600,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),

          // Executive Top Bus Header
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: _buildExecutiveTopBar(
              _vehicle,
              unifiedStatus,
              gateStatus,
              mediaPad,
            ),
          ),
        ],
      ),
    );
  }
}
