import 'dart:async';

import 'package:fleet_monitor/constant/app_theme.dart';
import 'package:fleet_monitor/constant/preferences.dart';
import 'package:fleet_monitor/cubits/alerts_cubit/alerts_cubit.dart';
import 'package:fleet_monitor/cubits/auth_cubit/auth_cubit.dart';
import 'package:fleet_monitor/cubits/home_cubit/home_cubit.dart';
import 'package:fleet_monitor/cubits/profile_cubit/profile_cubit.dart';
import 'package:fleet_monitor/cubits/single_track_cubit/single_track_cubit.dart';
import 'package:fleet_monitor/cubits/vehicles_cubit/vehicle_cubit.dart';
import 'package:fleet_monitor/models/route_stop_model.dart';
import 'package:fleet_monitor/models/vehicle_record.dart';
import 'package:fleet_monitor/repositorys/single_track_repository.dart';
import 'package:fleet_monitor/repositorys/vehicle_repository.dart';
import 'package:fleet_monitor/screens/login_screen.dart';
import 'package:fleet_monitor/screens/profile_screen.dart';
import 'package:fleet_monitor/services/lifecycle_refresh.dart';
import 'package:fleet_monitor/services/local_notification.dart';
import 'package:fleet_monitor/services/sse_client.dart';
import 'package:fleet_monitor/widgets/google_fleet_map.dart';
import 'package:fleet_monitor/widgets/native_vehicle_map.dart' show MapStopPin;
import 'package:fleet_monitor/widgets/parent_pin_picker.dart';
import 'package:fleet_monitor/widgets/resilient_web_view.dart';
import 'package:fleet_monitor/widgets/today_journey_drawer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gmaps;
import 'package:latlong2/latlong.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:share_plus/share_plus.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:fleet_monitor/l10n/app_strings.dart';

/// Locked single-map home for a "student" sub-user. Shows ONLY the live map of
/// the vehicle assigned to this sub-user — no drawer, no bottom nav, no
/// details. Profile + Logout are the only affordances (per owner spec).
///
/// Map source mirrors the single-vehicle view exactly: it loads the vehicle's
/// live web-map URL (`primaryMapUrl` = the server's tracking_url) in a WebView,
/// which self-refreshes over its own SSE — the same live map used elsewhere in
/// the app. The URL is built server-side per the superadmin map settings, so
/// any map-change (provider / native-vs-url) is honoured automatically. If no
/// web URL is available it falls back to the in-app native map.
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

  // Live position + telemetry feed (SSE + lifecycle-aware silent fallback),
  // mirroring SingleTrackCubit so Share Live Bus, Gate Status, RouteProgress,
  // and NativeVehicleMap stay real-time without ever reloading the WebView.
  SseClient? _sseClient;
  StreamSubscription<SseEvent>? _sseSub;
  DateTime? _lastLiveAt;
  LifecycleRefresh? _liveRefresh;
  final List<LatLng> _liveTrail = <LatLng>[];
  int _liveTrailVehicleId = 0;
  static const int _liveTrailMax = 300;

  // ── "My Stop" / ETA — floating control on the map edge ────────────────────
  // Same storage keys as the single-vehicle screen (my_stop_<vehicle.id>), so
  // a choice made on either screen is the same choice: it belongs to THIS
  // PHONE, and the bus-is-near subscription is keyed server-side by this
  // phone's FCM token. Nothing per-parent touches the shared account.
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
    _load();
  }

  @override
  void dispose() {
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
        _growLiveTrail(updated);
      });
      _startLiveSync(updated);
    } catch (_) {
      // Silent by design: next SSE event or poll tick will recover.
    }
  }

  /// One-shot fetch of the sub-user's assigned vehicle, then load its live
  /// web-map once (unless native map mode is selected). SSE + lifecycle
  /// refresh keep telemetry, gate status, Share card, and NativeVehicleMap live.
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
        } catch (_) {
          // Best-effort: fallback to list record when track settings fail.
        }
      }
      if (!mounted) return;
      _lastLiveAt = DateTime.now();
      setState(() {
        _vehicle = v;
        if (v != null) _growLiveTrail(v);
        _loading = false;
      });
      if (v == null) return;

      // Same URL resolution + native-mode check as the single-vehicle live view.
      final useNativeMode =
          v.settings?.mobileMapMode.toLowerCase() == 'native';
      final String url =
          v.primaryMapUrl.isNotEmpty ? v.primaryMapUrl : v.googleTrackingUrl;
      final Uri? parsed =
          (!useNativeMode && url.isNotEmpty) ? Uri.tryParse(url) : null;
      if (parsed == null) {
        _startLiveSync(v);
        _ensureMyStopLoaded(v);
        return; // native mode or no web URL -> native fallback in build()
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

  /// Load stops, active delay banner, skips, today's timeline, and saved stop.
  Future<void> _ensureMyStopLoaded(VehicleRecord vehicle) async {
    if (vehicle.imei.isEmpty) return;
    _loadDayTimeline(vehicle);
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
      // If local cache hasn't stored a choice yet (savedId == null) and this
      // phone already has a private Home Pin on the server, auto-adopt it.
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
    } catch (_) {
      // Older server / offline: keep control available without crashing.
    }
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
    final events = await _trackRepository.fetchDayTimeline(
      vehicleId: vehicle.id,
      imei: vehicle.imei,
    );
    if (mounted) setState(() => _timeline = events);
    return events;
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
    // 45 s cadence: refreshes ETA (when stop selected) + active bus delay banner.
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
    } catch (_) {
      // Keep the previous reading; a stale chip beats a spinner storm.
    }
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

    // Server-side subscription follows the choice, best-effort: the ETA chip
    // works without it, and a failed toggle must not lose the stop choice.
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
        SnackBar(content: Text(AppStrings.of(context).tf('stop_alert_failed', {'error': error.toString()}))),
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
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const ProfileScreen(isStudent: true),
      ),
    );
  }

  /// Same teardown as the shared drawer's logout: reset every root-scoped data
  /// cubit + stop streams BEFORE clearing the session, so the next user never
  /// sees stale data on first paint.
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
    if (_webController != null && !_forceNativeFallback) {
      _webController?.runJavaScript(
        'if (typeof recenterOnVehicle === "function") recenterOnVehicle();',
      );
      return;
    }
    setState(() => _recenterTick++);
  }

  Future<void> _toggleTraffic() async {
    final next = !_trafficOn;
    setState(() => _trafficOn = next);
    await LocalStorage.setValue('map_traffic_on', next ? '1' : '0');
    if (_webController != null && !_forceNativeFallback) {
      _webController?.runJavaScript(
        'if (typeof toggleTraffic === "function") toggleTraffic(document.getElementById("trafficBtn"));',
      );
    }
  }

  Widget _buildMapActionButtons() {
    final cardBg = Theme.of(context).cardTheme.color ?? Colors.white;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Material(
          color: cardBg,
          shape: const CircleBorder(),
          elevation: 4,
          shadowColor: Colors.black38,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: _recenterMap,
            child: const Tooltip(
              message: 'Re-center on bus',
              child: Padding(
                padding: EdgeInsets.all(11),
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
          color: _trafficOn ? AppTheme.primaryGreen : cardBg,
          shape: const CircleBorder(),
          elevation: 4,
          shadowColor: Colors.black38,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: _toggleTraffic,
            child: Tooltip(
              message: 'Live traffic',
              child: Padding(
                padding: const EdgeInsets.all(11),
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
    final isOffline = vehicle.isLiveStale;
    final speedKmh = vehicle.speed.round();
    final isMoving = vehicle.isMoving && speedKmh > 0;
    final String speedLabel = isOffline
        ? 'Offline'
        : (isMoving ? '$speedKmh km/h' : (vehicle.isIdle ? 'Idle' : 'Parked'));
    final Color dotColor = isOffline
        ? Colors.grey
        : (isMoving
            ? AppTheme.primaryGreen
            : (vehicle.isIdle ? const Color(0xFFD97706) : Colors.redAccent));

    String distLabel = '';
    if (progress?.stopsAway == 0) {
      distLabel = 'At stop';
    } else if (progress?.distanceToTargetM != null &&
        progress!.distanceToTargetM! > 0) {
      distLabel = '${formatDistanceCompact(progress.distanceToTargetM!)} away';
    }

    final ago = vehicle.lastUpdateLabel;

    return Material(
      color: (Theme.of(context).cardTheme.color ?? Colors.white)
          .withValues(alpha: 0.95),
      borderRadius: BorderRadius.circular(14),
      elevation: 3,
      shadowColor: Colors.black26,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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
                const SizedBox(width: 5),
                Text(
                  speedLabel,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: Theme.of(context).colorScheme.onSurface,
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
                  const SizedBox(width: 3),
                  Text(
                    distLabel,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.primaryBlue,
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
                  const SizedBox(width: 3),
                  Text(
                    ago,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: Colors.grey.shade600,
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildMap() {
    // 1) Live web map (only when server instructs 'url' AND fallback hasn't
    //    triggered), isolated from parent overlay rebuilds + SafeArea so iOS
    //    WKWebView never flashes or turns white under Impeller.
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
    // 2) Still loading the vehicle list.
    if (_loading && _vehicle == null) {
      return const Center(child: CircularProgressIndicator());
    }
    // 3) Native Google Maps SDK for every parent phone (avoids MapLibre GL
    //    native crashes on iOS & budget Android GPUs).
    if (_vehicle != null) {
      final stops = <MapStopPin>[
        for (final st in _routeStops)
          MapStopPin(
            st.latitude,
            st.longitude,
            st.seq > 0 ? '${st.seq}. ${st.name}' : st.name,
          ),
      ];
      return GoogleFleetMap(
        key: ValueKey<int>(_vehicle!.id),
        vehicles: <VehicleRecord>[_vehicle!],
        followVehicleId: _vehicle!.id,
        recenterTick: _recenterTick,
        showDefaultControls: false,
        trafficEnabledOverride: _trafficOn,
        trailPoints: _liveTrail
            .map((p) => gmaps.LatLng(p.latitude, p.longitude))
            .toList(),
        stops: stops,
        bottomInset: 64,
        onVehicleTap: (_) {},
      );
    }
    // 4) No vehicle assigned.
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Text(
          'No vehicle assigned yet.\nThe tracking map will appear once your vehicle is linked.',
          textAlign: TextAlign.center,
        ),
      ),
    );
  }

  /// Floating "My Stop" control on the map's right edge — the same visual
  /// language as a web map's side controls (round white card, soft shadow).
  /// Before a stop is chosen it is a compact round button; once chosen it
  /// grows into a pill carrying the live ETA, so the answer a parent opens
  /// the app for sits right on the map.
  Widget _buildMyStopControl(VehicleRecord vehicle) {
    final RouteStop? chosen = _myStopId == null
        ? null
        : _routeStops.where((s) => s.id == _myStopId).firstOrNull;

    if (chosen == null) {
      return Material(
        color: Theme.of(context).cardTheme.color ?? Colors.white,
        shape: const CircleBorder(),
        elevation: 4,
        shadowColor: Colors.black38,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () => _showMyStopPicker(vehicle),
          child: const Padding(
            padding: EdgeInsets.all(13),
            child: Icon(
              LucideIcons.mapPin,
              color: AppTheme.primaryGreen,
              size: 22,
            ),
          ),
        ),
      );
    }

    final isSkipped = _myStopId != null &&
        _mySkips.any((s) => s.stopId == _myStopId);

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
      etaSmall = 'ETA soon';
    } else {
      etaBig = '…';
      etaSmall = chosen.displayName;
    }

    return Material(
      color: Theme.of(context).cardTheme.color ?? Colors.white,
      borderRadius: BorderRadius.circular(18),
      elevation: 4,
      shadowColor: Colors.black38,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => _showMyStopPicker(vehicle),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 132),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const Icon(
                    LucideIcons.mapPin,
                    color: AppTheme.primaryGreen,
                    size: 15,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      etaBig,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        color: _stopEta?.hasEta == true
                            ? AppTheme.primaryGreen
                            : Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Icon(
                    _myStopAlert ? LucideIcons.bellRing : LucideIcons.bellOff,
                    size: 13,
                    color: _myStopAlert
                        ? AppTheme.primaryGreen
                        : Colors.grey.shade400,
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                etaSmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.grey.shade600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final String title = _vehicle?.displayName ?? 'Live Location';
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

    return Scaffold(
      body: Stack(
        children: <Widget>[
          Positioned.fill(
            child: RepaintBoundary(child: _buildMap()),
          ),
          Positioned(
            left: 12,
            right: 12,
            top: mediaPad.top + 84,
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
                              child: _buildLiveTelemetryPill(_vehicle!, progress),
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
          // Live "Today's Journey" timeline drawer trigger on bottom-left.
          if (_vehicle != null)
            Positioned(
              left: 12,
              bottom: mediaPad.bottom + 16,
              child: Material(
                color: Theme.of(context).cardTheme.color ?? Colors.white,
                borderRadius: BorderRadius.circular(24),
                elevation: 4,
                shadowColor: Colors.black38,
                child: InkWell(
                  borderRadius: BorderRadius.circular(24),
                  onTap: () {
                    final veh = _vehicle!;
                    showTodayJourneyDrawer(
                      context: context,
                      vehicle: veh,
                      events: _timeline,
                      highlightStopName: chosenStop?.name,
                      onRefresh: () => _loadDayTimeline(veh),
                      onLoadStopVisits: () => _trackRepository
                          .fetchStopVisitReport(imei: veh.imei),
                    );
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const Icon(
                          LucideIcons.calendarClock,
                          size: 16,
                          color: AppTheme.primaryBlue,
                        ),
                        const SizedBox(width: 7),
                        Text(
                          strings.t('today_journey'),
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          // Live Parent Share Card button on bottom-right.
          if (_vehicle != null)
            Positioned(
              right: 12,
              bottom: mediaPad.bottom + 16,
              child: Material(
                color: Theme.of(context).cardTheme.color ?? Colors.white,
                borderRadius: BorderRadius.circular(24),
                elevation: 4,
                shadowColor: Colors.black38,
                child: InkWell(
                  borderRadius: BorderRadius.circular(24),
                  onTap: () {
                    final veh = _vehicle!;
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
                    parts.add('Speed: ${veh.speed.round()} km/h (Today: ${veh.todayKm.toStringAsFixed(1)} km)');
                    if (_activeDelay != null) {
                      parts.add('Delay Notice: ${_activeDelay!.delayMinutes} min');
                    }
                    if (busLat != 0 || busLng != 0) {
                      parts.add('Live Pin: https://maps.google.com/?q=$busLat,$busLng');
                    }
                    Share.share(parts.join('\n'));
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const Icon(
                          LucideIcons.share2,
                          size: 16,
                          color: AppTheme.primaryGreen,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          strings.t('share_live_bus'),
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          // Auto pickup/drop proof card when the bus halted near parent's Home Pin.
          if (halt != null)
            Positioned(
              left: 12,
              right: 12,
              bottom: mediaPad.bottom + 72,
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
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF065F46),
                              ),
                            ),
                            Text(
                              strings.tf('home_pin_halt_sub', {
                                'dur': haltDurTxt,
                                'time': halt.time,
                              }),
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF047857),
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.close, size: 17, color: Color(0xFF047857)),
                        onPressed: () => setState(() => _dismissedHaltProof = true),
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
              bottom: mediaPad.bottom + 72,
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
                              color: AppTheme.primaryGreen
                                  .withValues(alpha: 0.12),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              LucideIcons.home,
                              size: 16,
                              color: AppTheme.primaryGreen,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              strings.t('pin_prompt_title'),
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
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
                        style: TextStyle(
                          fontSize: 12,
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
                                backgroundColor: AppTheme.primaryGreen,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                                textStyle: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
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
                              textStyle: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            onPressed: _pinningCurrentLoc
                                ? null
                                : () {
                                    setState(() => _showPinPrompt = false);
                                    _showMyStopPicker(_vehicle!);
                                  },
                            child: Text(
                              strings.t('pick_on_map'),
                            ),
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
                              style: TextStyle(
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
          // Solid top header — taller and flush to the top edge so it covers
          // the web map's own controls (follow / layer buttons) that a
          // student sub-user shouldn't see. Vehicle name + profile + logout.
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: Container(
              padding: EdgeInsets.fromLTRB(16, mediaPad.top + 14, 8, 16),
              decoration: BoxDecoration(
                color: Theme.of(context).cardTheme.color ?? Colors.white,
                borderRadius: const BorderRadius.only(
                  bottomLeft: Radius.circular(18),
                  bottomRight: Radius.circular(18),
                ),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.12),
                    blurRadius: 10,
                  ),
                ],
              ),
              child: Row(
                children: <Widget>[
                  const Icon(LucideIcons.mapPin,
                      size: 20, color: Color(0xFF4A688A)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Profile',
                    icon: const Icon(LucideIcons.user, size: 22),
                    onPressed: _openProfile,
                  ),
                  IconButton(
                    tooltip: 'Logout',
                    icon: const Icon(LucideIcons.logOut, size: 22),
                    onPressed: _logout,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
